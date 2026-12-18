"""Python port of FocusGuard's hosts-file and site-name logic, used to test it without Windows.
Run: python dev/test_hosts_logic.py   (keep in sync with the PowerShell functions of the same names)"""
import os, re
HERE = os.path.dirname(os.path.abspath(__file__))
MS = '# >>> FocusGuard block list - managed automatically, edits are undone >>>'
ME = '# <<< FocusGuard block list end <<<'
DOM = re.compile(r'^([a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?\.)+[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])$')

def test_domain(n): return bool(n) and len(n) <= 253 and bool(DOM.match(n))          # Test-Domain
def site_name(t):                                                                     # ConvertTo-SiteName
    if not t: return None
    s = t.strip().lower()
    s = re.sub(r'^[a-z][a-z0-9+.-]*://', '', s, count=1)
    s = re.split(r'[/?#:]', s)[0]
    s = re.sub(r'^\*\.', '', s, count=1); s = re.sub(r'^www\.', '', s, count=1); s = s.rstrip('.')
    return s if test_domain(s) else None
def build(names):                                                                     # Build-HostsSection
    seen, u = set(), []
    for x in names:
        d = (x or '').strip().lower()
        if not d or d.startswith('#') or d in seen: continue
        seen.add(d); u.append(d)
    out = MS + '\r\n' + f'# {len(u)} hostnames, 9 per line. Changes here are undone within a minute.\r\n'
    for i in range(0, len(u), 9): out += '0.0.0.0 ' + ' '.join(u[i:i + 9]) + '\r\n'
    return out + ME + '\r\n'
def remove(t):                                                                        # Remove-HostsSection
    if not t: return ''
    return re.sub('(?s)' + re.escape(MS) + '.*?' + re.escape(ME) + r'[^\n]*(\r?\n)?', '\r\n', t).rstrip()
def ensure(cur, section):                                                             # Ensure-Hosts
    base = remove(cur); new = base + '\r\n\r\n' + section if base else section
    return new, new != cur
def count(t):                                                                         # Get-HostsBlockedCount
    m = re.search('(?s)' + re.escape(MS) + '(.*?)' + re.escape(ME), t)
    return sum(len(l.split(' ')) - 1 for l in re.split(r'\r?\n', m.group(1)) if l.startswith('0.0.0.0 ')) if m else 0

ok = True
def check(name, cond):
    global ok; ok &= bool(cond); print(('PASS ' if cond else 'FAIL ') + name)

for k, v in {'https://www.Reddit.com/r/x?y=1': 'reddit.com', 'reddit.com': 'reddit.com', '*.example.org': 'example.org',
             'x.com:443': 'x.com', 'old.reddit.com.': 'old.reddit.com', 'localhost': None, '1.2.3.4': None, '': None}.items():
    check(f'site_name({k!r}) == {v!r}', site_name(k) == v)

lst = [l for l in open(os.path.join(HERE, '..', 'blocklist.txt'), newline='').read().split('\r\n') if l]
extra = [p + 'reddit.com' for p in ('', 'www.', 'm.', 'mobile.')] + ['dns.google', 'torproject.org']
sec = build(lst + extra)
check(f'all {len(lst)} bundled entries pass Test-Domain', all(test_domain(d) for d in lst))
check('section counts every unique name', count(sec) == len(set(lst + extra)))
check('at most 9 names per line', max(len(l.split(' ')) - 1 for l in sec.split('\r\n') if l.startswith('0.0.0.0')) == 9)
default = '# Copyright (c) 1993-2009 Microsoft Corp.\r\n#\r\n127.0.0.1 myrouter.lan\r\n'
h1, c1 = ensure(default, sec); h2, c2 = ensure(h1, sec)
check('first apply writes, second is a no-op', c1 and not c2)
check('existing hosts lines kept', '127.0.0.1 myrouter.lan' in h1)
check('edited block is restored', ensure(h1.replace('0.0.0.0 ' + lst[0], '#0.0.0.0 ' + lst[0]), sec)[0] == h1)
h = h1.replace(ME, '')
for _ in range(2): h, _c = ensure(h, sec)
check('deleted end marker settles within 2 cycles', h == h1 and not ensure(h, sec)[1])
check('lines added after the block survive', '127.0.0.1 later.lan' in ensure(h1 + '127.0.0.1 later.lan\r\n', sec)[0])
check('uninstall gives back the original file', remove(h1) + '\r\n' == default.rstrip() + '\r\n')
print('ALL PASS' if ok else 'SOME FAILED')
