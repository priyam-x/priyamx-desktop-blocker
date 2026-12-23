# Makes the key for signed FocusGuard updates. Run ONCE, on YOUR PC:
#   powershell -NoProfile -ExecutionPolicy Bypass -File dev\make-signing-key.ps1
# It saves signing\private-key.xml (SECRET: never share it, never commit it, keep a copy somewhere safe)
# and prints the public key. Send only the public key text to the developer.
$root = Split-Path -Parent $PSScriptRoot
$dir = Join-Path $root 'signing'
New-Item -ItemType Directory -Path $dir -Force | Out-Null
$priv = Join-Path $dir 'private-key.xml'
if (Test-Path -LiteralPath $priv) { 'A key already exists. Not replacing it.'; exit 1 }
$rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider 2048
[IO.File]::WriteAllText($priv, $rsa.ToXmlString($true), [Text.Encoding]::ASCII)
'Private key saved to: ' + $priv
'Public key (send this text to the developer):'
$rsa.ToXmlString($false)
