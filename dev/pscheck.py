"""Rough static checks for a Windows PowerShell 5.1 script (no PowerShell available here)."""
import re, sys
path = sys.argv[1] if len(sys.argv) > 1 else __import__("os").path.join(__import__("os").path.dirname(__file__), "..", "FocusGuard.ps1")
src = open(path, encoding='utf-8').read()
problems = []

# 1. ASCII only (PS 5.1 reads BOM-less files as ANSI)
for i, line in enumerate(src.split('\n'), 1):
    if any(ord(c) > 127 for c in line):
        problems.append(f'non-ASCII on line {i}')

# 2. tokenizer: strip strings/comments, keep code; check bracket balance
code = []          # code characters with strings blanked
heres = []         # (kind, text)
i, n = 0, len(src)
stack = []
def err(msg, pos):
    line = src.count('\n', 0, pos) + 1
    problems.append(f'{msg} at line {line}')

def parse_code(i, stop=None):
    """parse code until `stop` char at depth 0 (for $( ... ) inside strings)"""
    depth = 0
    while i < n:
        c = src[i]
        if c == '<' and src.startswith('<#', i):
            j = src.find('#>', i)
            if j < 0: err('unclosed block comment', i); return n
            i = j + 2; continue
        if c == '#':
            j = src.find('\n', i); i = n if j < 0 else j; continue
        if c == '@' and src[i+1:i+2] in ("'", '"') and src[i+2:i+3] in ('\n', '\r'):
            q = src[i+1]
            m = re.compile(r'\n' + q + '@').search(src, i)
            if not m: err('unclosed here-string', i); return n
            heres.append((q, src[i+3:m.start()+1], src.count('\n', 0, i) + 1))
            if q == '"': scan_dq_subexpr(src[i+3:m.start()], i+3)
            code.append(' '); i = m.end(); continue
        if c == "'":
            j = i + 1
            while True:
                j = src.find("'", j)
                if j < 0: err('unclosed single quote', i); return n
                if src[j+1:j+2] == "'": j += 2; continue
                break
            code.append("''"); i = j + 1; continue
        if c == '"':
            j = i + 1
            while j < n:
                if src[j] == '`': j += 2; continue
                if src[j] == '$' and src[j+1:j+2] == '(':
                    j = parse_code(j + 2, stop=')'); continue
                if src[j] == '"':
                    if src[j+1:j+2] == '"': j += 2; continue
                    break
                j += 1
            else:
                err('unclosed double quote', i); return n
            code.append('""'); i = j + 1; continue
        if c == '`': code.append(src[i:i+2]); i += 2; continue
        if c in '({[':
            stack.append((c, i)); depth += 1
        elif c in ')}]':
            if stop == ')' and c == ')' and depth == 0:
                return i + 1
            if not stack: err(f'unmatched {c}', i)
            else:
                o, p = stack.pop()
                if {'(': ')', '{': '}', '[': ']'}[o] != c: err(f'mismatched {o}...{c}', i)
            depth -= 1
        code.append(c); i += 1
    return i

def scan_dq_subexpr(text, base):
    pass  # expandable here-strings only use simple $( ) here; checked visually

parse_code(0)
for o, p in stack: err(f'unclosed {o}', p)
codetext = ''.join(code)

# 3. every Verb-Noun command is defined or a known cmdlet
defined = set(re.findall(r'(?im)^\s*function\s+([A-Za-z]+-[A-Za-z0-9]+)', src))
known = set('''Join-Path Split-Path Test-Path Sort-Object Get-Command New-Item Copy-Item Remove-Item Get-Item Get-ChildItem Get-Content Set-Content
Add-Content Get-FileHash Unblock-File Get-Acl Set-Location Start-Sleep Start-Process New-Object Add-Type
Where-Object ForEach-Object Select-Object Measure-Object ConvertTo-Json ConvertFrom-Json Out-Null Write-Output
Get-NetAdapter Get-DnsClientServerAddress Set-DnsClientServerAddress Clear-DnsClientCache Resolve-DnsName
Get-CimInstance Invoke-CimMethod Stop-Process'''.split())
for name in sorted(set(re.findall(r'(?<![\w$.:-])([A-Z][a-z]+-[A-Z][A-Za-z0-9]+)(?![\w-])', codetext))):
    if name not in defined and name not in known:
        problems.append(f'unknown command {name}')
for name in sorted(defined):
    if len(re.findall(r'(?<![\w-])' + re.escape(name) + r'(?![\w-])', codetext)) < 2:
        problems.append(f'function {name} is never called')

# 4. $script: variables read but never assigned
assigned = set(re.findall(r'\$script:(\w+)\s*=(?!=)', src))
for v in sorted(set(re.findall(r'\$script:(\w+)', src)) - assigned):
    problems.append(f'$script:{v} read but never assigned')

# 5. here-string terminators must start the line
for m in re.finditer(r'(?m)^(.+)(["\']@)\s*$', src):
    if m.group(1).strip() and not m.group(1).rstrip().endswith(('=', '(', 'return')):
        problems.append(f'possible indented here-string end: {m.group(0).strip()[:40]}')

print(f'{path}: {len(src.splitlines())} lines, {len(defined)} functions, {len(heres)} here-strings')
for p in problems: print('  PROBLEM:', p)
if not problems: print('  no problems found')
open('heres.txt', 'w').write('\n=====\n'.join(f'{k} line {l}\n{t}' for k, t, l in heres))
