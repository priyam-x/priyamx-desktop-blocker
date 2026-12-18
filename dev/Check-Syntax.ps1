# Safe check for FocusGuard.ps1 - changes nothing on the PC (the logic tests only use a temp folder).
#   powershell -NoProfile -ExecutionPolicy Bypass -File dev\Check-Syntax.ps1
$root = Split-Path -Parent $PSScriptRoot
$file = Join-Path $root 'FocusGuard.ps1'
$failed = $false

# 1. Real PowerShell parser
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$tokens, [ref]$errors)
if ($errors -and $errors.Count -gt 0) {
    foreach ($e in $errors) { 'PARSE ERROR line {0} col {1}: {2}' -f $e.Extent.StartLineNumber, $e.Extent.StartColumnNumber, $e.Message }
    $failed = $true
} else { 'OK   parses cleanly' }

# 2. Launcher embedded in the script must match FocusGuard.bat
$text = [IO.File]::ReadAllText($file)
$m = [regex]::Match($text, '(?s)\$script:BatContent = \(@''\r?\n(.*?)\r?\n''@\)')
$bat = [IO.File]::ReadAllText((Join-Path $root 'FocusGuard.bat')).TrimEnd()
if ($m.Success -and (($m.Groups[1].Value -replace "`r?`n", "`r`n") -eq ($bat -replace "`r?`n", "`r`n"))) { 'OK   launcher copy matches FocusGuard.bat' }
else { 'FAIL launcher copy differs from FocusGuard.bat'; $failed = $true }

# 3. ASCII only (Windows PowerShell 5.1 reads BOM-less files as ANSI)
if ($text -match '[^\x00-\x7F]') { 'FAIL non-ASCII characters found'; $failed = $true } else { 'OK   ASCII only' }

# 4. Functions that are called but not defined (rough check)
$funcs = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { $_.Name })
$calls = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ } | Sort-Object -Unique)
$missing = @($calls | Where-Object { ($funcs -notcontains $_) -and -not (Get-Command $_ -ErrorAction SilentlyContinue) })
if ($missing.Count -gt 0) { 'FAIL unknown commands: ' + ($missing -join ', '); $failed = $true } else { 'OK   every command exists' }

# 5. Logic tests (dev\Test-Logic.ps1). Also safe: they only use a temp folder.
$exe = @('powershell.exe', 'pwsh.exe', 'pwsh' | ForEach-Object { Join-Path $PSHOME $_ } | Where-Object { Test-Path -LiteralPath $_ })[0]
$out = @(& $exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Test-Logic.ps1') 2>&1 | ForEach-Object { "$_" })
$passed = @($out | Where-Object { $_ -like 'PASS *' }).Count
if ($LASTEXITCODE -eq 0 -and $passed -gt 0) { "OK   logic tests: $passed passed" }
else { $out | Where-Object { $_ -notlike 'PASS *' } | ForEach-Object { '     ' + $_ }; 'FAIL logic tests'; $failed = $true }

if ($failed) { exit 1 } else { 'All checks passed.' }
