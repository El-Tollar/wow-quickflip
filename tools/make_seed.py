"""Build SeedData.lua and users/<character>.lua from a QuickFlip saved-variables file.

    python tools/make_seed.py ["<...>/WTF/Account/<ACCOUNT>/SavedVariables/QuickFlip.lua"] [Horde|Alliance]

With no path, the newest QuickFlip.lua under this game folder's WTF/Account/*/SavedVariables
is used (the addon sits in <game>/Interface/AddOns/QuickFlip).

SeedData.lua holds market data only: the price and volume history of every followed good, and
the vendors that were seen. Nothing about the player.

users/<character>.lua holds one character's own record (stock, ledger, mail memory, track
record) and the account's settings, so that character can carry on from another computer:
the addon loads it at login when it is newer than what that computer has. The files are
listed in QuickFlip.toc, which this script keeps up to date. THESE FILES ARE PUBLIC if the
repository is: they show what the character holds and trades.

The game writes the saved-variables file on /reload or logout, so do one of those first.
"""
import glob
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

BS = chr(92)
STR = '"(?:[^"' + BS + BS + ']|' + BS + BS + '.)*"'
TOK = re.compile(r'\s*(?:(--[^\n]*)|(\{)|(\})|(\[)|(\])|(=)|(,)|(' + STR + r')|(-?(?:\d+\.?\d*(?:e[-+]?\d+)?|inf|nan))|(true|false|nil)|([A-Za-z_]\w*))', re.S)


UNESC = re.compile(BS + BS + '(.)', re.S)


def parse(text):
    pos = 0

    def nxt():
        nonlocal pos
        while True:
            m = TOK.match(text, pos)
            if not m:
                if not text[pos:].strip():
                    pos = len(text)
                    return None
                raise SystemExit('parse error at %d: %r' % (pos, text[pos:pos + 60]))
            pos = m.end()
            if not m.group(1):
                return m

    def peek():
        nonlocal pos
        save = pos
        m = nxt()
        pos = save
        return m

    def val():
        m = nxt()
        if m.group(2):
            d, i = {}, 1
            while True:
                m2 = peek()
                if m2.group(3):
                    nxt()
                    break
                if m2.group(4):
                    nxt()
                    k = val()
                    nxt()
                    nxt()
                    d[k] = val()
                else:
                    d[i] = val()
                    i += 1
                m3 = peek()
                if m3 and m3.group(7):
                    nxt()
            return d
        if m.group(8):
            return UNESC.sub(lambda e: {'n': '\n', 'r': '\r'}.get(e.group(1), e.group(1)), m.group(8)[1:-1])
        if m.group(9):
            t = m.group(9)
            return float(t) if ('.' in t or 'e' in t or 'n' in t) else int(t)
        if m.group(10):
            return {'true': True, 'false': False, 'nil': None}[m.group(10)]
        raise SystemExit('parse error at %d' % pos)

    nxt()
    nxt()
    return val()


def lua_str(s):
    return '"' + str(s).replace(BS, BS + BS).replace('"', BS + '"').replace('\n', BS + 'n').replace('\r', BS + 'r') + '"'


def lua_val(v, out):
    """Any saved value, written back as Lua."""
    if isinstance(v, dict):
        out.append('{')
        for k, x in v.items():
            if x is None:
                continue
            out.append('[%s]=' % (lua_str(k) if isinstance(k, str) else lua_num(k)))
            lua_val(x, out)
            out.append(',')
        out.append('}')
    elif isinstance(v, bool):
        out.append('true' if v else 'false')
    elif isinstance(v, str):
        out.append(lua_str(v))
    else:
        out.append(lua_num(v))


def lua_num(n):
    if isinstance(n, float):
        if n != n:
            return '0'
        if n in (float('inf'), float('-inf')):
            return 'math.huge' if n > 0 else '-math.huge'
        return repr(n)
    return str(n)


def write_users(db, saved):
    """users/<character>.lua for every character with something recorded, and the .toc lines."""
    udir = os.path.join(ROOT, 'users')
    os.makedirs(udir, exist_ok=True)
    files = []
    for who, me in sorted((db.get('chars') or {}).items()):
        if not isinstance(me, dict) or not (me.get('ledger') or me.get('pos')):
            continue
        fname = re.sub(r'[^A-Za-z0-9-]', '_', str(who).rstrip('-')) or 'character'
        out = ['local _, ns = ...\n',
               '-- One character\'s own record, written by tools/make_seed.py; don\'t edit by hand.\n',
               '-- Loaded at login by that character only, and only when it is newer than what this\n',
               '-- computer already has (see ns.ImportUser in Core.lua).\n',
               'ns.Users = ns.Users or {}\n',
               'ns.Users[%s] = { at = %d, settings = ' % (lua_str(who), int(me.get('savedAt') or saved))]
        lua_val(db.get('settings') or {}, out)
        out.append(', data = ')
        lua_val(me, out)
        out.append(' }\n')
        path = os.path.join(udir, fname + '.lua')
        with open(path, 'w', encoding='utf-8', errors='surrogateescape', newline='\n') as f:
            f.write(''.join(out))
        files.append(fname + '.lua')
        print('%s: %s, %.0f KB' % (path, who, os.path.getsize(path) / 1024))
    all_user_files = sorted(f for f in os.listdir(udir) if f.lower().endswith('.lua'))
    toc = os.path.join(ROOT, 'QuickFlip.toc')
    raw = open(toc, encoding='utf-8', newline='').read()
    nl = '\r\n' if '\r\n' in raw else '\n'
    lines = [l for l in raw.replace('\r\n', '\n').split('\n') if not l.lower().startswith('users')]
    at = lines.index('Core.lua')
    lines[at:at] = ['users' + BS + f for f in all_user_files]
    new = nl.join(lines)
    if new != raw:
        with open(toc, 'w', encoding='utf-8', newline='') as f:
            f.write(new)


def main():
    args = sys.argv[1:]
    faction = 'Horde'
    if args and args[-1] in ('Horde', 'Alliance'):
        faction = args.pop()
    if args:
        src = args[0]
    else:
        found = glob.glob(os.path.join(ROOT, '..', '..', '..', 'WTF', 'Account', '*', 'SavedVariables', 'QuickFlip.lua'))
        if not found:
            print('no saved-variables file found under the game folder: nothing rebuilt')
            return
        src = max(found, key=os.path.getmtime)
    db = parse(open(src, encoding='utf-8', errors='surrogateescape').read())
    hist = (db.get('hist') or {}).get(faction) or {}
    vendors = (db.get('vendors') or {}).get(faction) or {}
    sellers = (db.get('sellers') or {}).get(faction) or {}
    saved = int(os.path.getmtime(src))

    base = min((min(h['t'].values()) for h in hist.values() if h.get('t')), default=saved)
    out = ['local _, ns = ...', '',
           '-- Market data to start from, so a fresh install has price ranges and volumes at once.',
           '-- Generated by tools/make_seed.py from one player\'s scans; don\'t edit by hand.',
           '-- Prices are those of one server and one faction, at the time below: they are only',
           '-- loaded for that faction, and only readings from the last 7 days count.',
           '-- hist[item] = "bucket:lowest:highest:listed:sold;..."  (bucket = 10 minutes after base)',
           'ns.Seed = { at = %d, faction = %s, base = %d, hist = {}, vendors = {}, sellers = {} }' % (saved, lua_str(faction), base),
           'local H, V, X = ns.Seed.hist, ns.Seed.vendors, ns.Seed.sellers', '']
    goods = rows = 0
    for gid in sorted(k for k in hist if isinstance(k, int)):
        h = hist[gid]
        n = len(h.get('t') or {})
        parts = []
        for i in range(1, n + 1):
            parts.append('%d:%d:%d:%d:%d' % ((h['t'][i] - base) // 600, round(h['lo'][i]), round(h['hi'][i]),
                                             round(h['q'][i]), round(h['s'][i] or 0)))
        if parts:
            out.append('H[%d] = "%s;"' % (gid, ';'.join(parts)))
            goods += 1
            rows += len(parts)
    out.append('')
    nv = 0
    for gid in sorted(k for k in vendors if isinstance(k, int)):
        v = vendors[gid]
        if v.get('seed') or not v.get('p') or not v.get('npc'):
            continue                      # (picks from the bundled vendor list are already shipped)
        fields = ['p = %s' % repr(float(v['p'])), 'stack = %d' % (v.get('stack') or 1), 'npc = ' + lua_str(v['npc']),
                  'zone = ' + lua_str(v.get('zone') or '?')]
        for k in ('map', 'perBuy', 'npcId'):
            if v.get(k):
                fields.append('%s = %d' % (k, v[k]))
        for k in ('x', 'y'):
            if v.get(k):
                fields.append('%s = %.4f' % (k, v[k]))
        if v.get('limited'):
            fields.append('limited = true')
        if v.get('name'):
            fields.append('name = ' + lua_str(v['name']))
        out.append('V[%d] = { %s }' % (gid, ', '.join(fields)))
        nv += 1
    # every vendor seen selling a good (the player's own sightings only), by NPC id
    out.append('')
    ns_ = 0
    for gid in sorted(k for k in sellers if isinstance(k, int)):
        ents = []
        by = sellers[gid] if isinstance(sellers[gid], dict) else {}
        for npc in sorted(k for k in by if isinstance(k, int)):
            s = by[npc]
            if not isinstance(s, dict) or s.get('shared') or not s.get('p') or not s.get('npc'):
                continue
            fields = ['p = %s' % repr(float(s['p'])), 'stack = %d' % (s.get('stack') or 1), 'npc = ' + lua_str(s['npc']),
                      'zone = ' + lua_str(s.get('zone') or '?')]
            for k in ('map', 'perBuy'):
                if s.get(k):
                    fields.append('%s = %d' % (k, s[k]))
            for k in ('x', 'y'):
                if s.get(k):
                    fields.append('%s = %.4f' % (k, s[k]))
            if s.get('limited'):
                fields.append('limited = true')
            ents.append('[%d] = { %s }' % (npc, ', '.join(fields)))
        if ents:
            out.append('X[%d] = { %s }' % (gid, ', '.join(ents)))
            ns_ += len(ents)
    dst = os.path.join(ROOT, 'SeedData.lua')
    with open(dst, 'w', encoding='utf-8', errors='surrogateescape', newline='\n') as f:
        f.write('\n'.join(out) + '\n')
    print('%s: %d goods, %d readings, %d vendor goods, %d vendor sightings, %.0f KB'
          % (dst, goods, rows, nv, ns_, os.path.getsize(dst) / 1024))
    write_users(db, saved)


if __name__ == '__main__':
    main()
