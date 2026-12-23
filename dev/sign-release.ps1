# Signs FocusGuard.ps1 for an update. Run on YOUR PC, after the version number changed:
#   powershell -NoProfile -ExecutionPolicy Bypass -File dev\sign-release.ps1
# Writes FocusGuard.sig next to the script. Then build the installer (installer\build.sh).
$root = Split-Path -Parent $PSScriptRoot
$priv = Join-Path $root 'signing\private-key.xml'
if (-not (Test-Path -LiteralPath $priv)) { throw 'No signing\private-key.xml. Run dev\make-signing-key.ps1 first.' }
$bytes = [IO.File]::ReadAllBytes((Join-Path $root 'FocusGuard.ps1'))
$rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider
$rsa.FromXmlString([IO.File]::ReadAllText($priv))
$sig = $rsa.SignData($bytes, 'SHA256')
[IO.File]::WriteAllText((Join-Path $root 'FocusGuard.sig'), [Convert]::ToBase64String($sig), [Text.Encoding]::ASCII)
'Signed. Wrote FocusGuard.sig'
