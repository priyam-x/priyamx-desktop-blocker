<#
    FocusGuard 1.0 - blocks adult websites on this Windows PC, plus the apps and words
    you choose. Locks until a date, or behind a turn-off wait (time delay).

    Layers
      * Hosts file : ~77,000 known adult domains point to 0.0.0.0
                     (list: StevenBlack/hosts "porn-only", refreshed daily).
      * DNS filter : every active network adapter uses CleanBrowsing's free filter,
                     which also catches new adult sites and forces SafeSearch.
      * Browsers   : Chrome / Edge / Brave / Firefox are told not to use their own
                     "secure DNS" (which would skip the filter) and to force SafeSearch.
      * Helper     : runs as the protected user, in his session. Closes blocked apps,
                     and browser tabs whose title has a blocked word.
      * Guard      : two scheduled tasks run as SYSTEM, so one of them runs every minute.
                     They undo changes, restore each other and the files if deleted,
                     and lock the files so normal admin rights can't edit them.
      * Time lock  : removal only works after the lock date, checked against internet
                     time, so changing the PC clock doesn't help. The lock can only be
                     made longer or stricter, never shorter. Time delay: turning it
                     off needs a wait (24 hours to 7 days), then a confirm within 24 hours.

    Modes
      (no arguments)   control panel - needs admin; FocusGuard.bat takes care of that
      -Mode Enforce    one guard cycle - this is what the scheduled tasks run
      -Mode Helper     closes blocked apps and pages - runs as the protected user, in his session
      -Mode Lib        defines the functions and runs nothing (used by dev\Test-Logic.ps1)
#>
param(
    [ValidateSet('Panel', 'Enforce', 'Helper', 'Lib')]
    [string]$Mode = 'Panel'
)

# Paths for the hosts file and registry differ for 32-bit processes, so always run 64-bit.
if ($Mode -ne 'Lib' -and [Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
    $native = Join-Path $env:SystemRoot 'Sysnative\WindowsPowerShell\v1.0\powershell.exe'
    & $native -NoProfile -ExecutionPolicy Bypass -STA -File $PSCommandPath -Mode $Mode
    exit $LASTEXITCODE
}

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------- settings
$script:Version    = '1.1'
$script:SysRoot    = $(if ($env:SystemRoot) { $env:SystemRoot } else { 'C:\Windows' })
$script:ProgFiles  = $(if ($env:ProgramW6432) { $env:ProgramW6432 } elseif ($env:ProgramFiles) { $env:ProgramFiles } else { 'C:\Program Files' })
$script:ProgData   = $(if ($env:ProgramData) { $env:ProgramData } else { 'C:\ProgramData' })
$script:AppDir     = Join-Path $script:ProgFiles 'FocusGuard'
$script:DataDir    = Join-Path $script:ProgData 'FocusGuard'
$script:InboxDir   = Join-Path $script:DataDir 'inbox'
$script:BeatDir    = Join-Path $script:DataDir 'beat'   # helper heartbeats (users may write here)
# Verified in-place updates: the setup puts FocusGuard.ps1 + FocusGuard.sig here (users may write).
$script:UpdateDir  = Join-Path $script:DataDir 'update'
# Public key for update signatures (RSA XML, made by dev\make-signing-key.ps1). Empty = updates refused.
$script:UpdatePublicKey = ''
# TEST BUILD ONLY. installer\build.sh sets this line to $true for the test installer. In the release
# build it stays $false, and then the test switch below does nothing at all.
$script:TestBuild  = $false
$script:TestOffFlagPath = Join-Path $script:DataDir 'test-blocking-off.flag'
$script:AppScript  = Join-Path $script:AppDir 'FocusGuard.ps1'
$script:DataScript = Join-Path $script:DataDir 'FocusGuard.ps1'
$script:AppBat     = Join-Path $script:AppDir 'FocusGuard.bat'
$script:ConfigPath = Join-Path $script:DataDir 'config.json'
$script:StatusPath = Join-Path $script:InboxDir 'status.json'
$script:LogPath    = Join-Path $script:DataDir 'log.txt'
$script:HostsPath  = Join-Path $script:SysRoot 'System32\drivers\etc\hosts'
$script:Icacls     = Join-Path $script:SysRoot 'System32\icacls.exe'
$script:RegSub     = 'SOFTWARE\FocusGuard'
$script:TaskMain   = 'FocusGuard Enforcer'
$script:TaskWatch  = 'FocusGuard Watchdog'
$script:TaskRepair = 'FocusGuard Repair'
# SYSTEM: full control. Administrators: read + run only. Signed-in users: read.
$script:TaskSddl   = 'D:P(A;;FA;;;SY)(A;;FRFX;;;BA)(A;;FR;;;AU)'
$script:ListUrl    = 'https://raw.githubusercontent.com/StevenBlack/hosts/master/alternates/porn-only/hosts'
$script:MarkStart  = '# >>> FocusGuard block list - managed automatically, edits are undone >>>'
$script:MarkEnd    = '# <<< FocusGuard block list end <<<'
$script:MaxDays    = 365
$script:MaxDelayHours = 168   # longest time-delay choice (7 days)
# Get-NetworkUtc asks these sites for the real time. Blocking them would make removal impossible.
$script:TimeSites = @('google.com', 'microsoft.com', 'cloudflare.com', 'github.com')
$script:HelperStaleSec = 90   # a helper that hasn't answered for this long is ended by the guard
$script:ConfirmHours  = 24    # after the wait ends, he has this long to confirm turning it off
$script:DelayChoices  = @(24, 48, 72, 168)

# CleanBrowsing free filters (cleanbrowsing.org/filters)
$script:DnsStandard = @('185.228.168.10', '185.228.169.11', '2a0d:2a00:1::1', '2a0d:2a00:2::1')   # Adult Filter
$script:DnsStrict   = @('185.228.168.168', '185.228.169.168', '2a0d:2a00:1::', '2a0d:2a00:2::')   # Family Filter
# Used only while CleanBrowsing is not answering, so the internet keeps working (still filtered).
$script:DnsFallback = @('1.1.1.3', '1.0.0.3', '2606:4700:4700::1113', '2606:4700:4700::1003')    # Cloudflare for Families

# Ways around a DNS filter: public DNS-over-HTTPS servers, and the Tor Browser download site.
$script:BypassHosts = @(
    'dns.google', 'dns.google.com', 'cloudflare-dns.com', 'mozilla.cloudflare-dns.com',
    'chrome.cloudflare-dns.com', 'one.one.one.one', '1dot1dot1dot1.cloudflare-dns.com',
    'security.cloudflare-dns.com', 'family.cloudflare-dns.com',
    'dns.quad9.net', 'dns9.quad9.net', 'dns10.quad9.net', 'dns11.quad9.net',
    'doh.opendns.com', 'dns.nextdns.io', 'dns.adguard-dns.com', 'dns.adguard.com',
    'unfiltered.adguard-dns.com', 'doh.mullvad.net', 'dns.mullvad.net',
    'freedns.controld.com', 'dns.controld.com', 'doh.dns.sb', 'dns.alidns.com', 'doh.pub',
    'torproject.org', 'www.torproject.org', 'dist.torproject.org', 'bridges.torproject.org'
)

# ---- app and word blocking (only for the Windows accounts in ProtectedUsers)
# Browsers whose active-tab title is checked for blocked words (process names, lower case).
# Tor Browser runs as firefox.exe.
$script:BrowserProcs = @(
    'chrome', 'msedge', 'firefox', 'brave', 'opera', 'vivaldi', 'chromium', 'waterfox', 'librewolf',
    'floorp', 'zen', 'thorium', 'arc', 'whale', 'browser', 'yandex', 'iexplore', 'palemoon', 'seamonkey',
    'maxthon', 'dragon', 'iron', 'epic', 'slimjet', 'ucbrowser', 'torch', 'avastbrowser', 'avgbrowser', 'ccleanerbrowser',
    'duckduckgo', 'mullvadbrowser'
)
# Programs that can never be blocked: Windows itself, security, consoles, and what FocusGuard runs on.
$script:CriticalApps = @(
    'explorer.exe', 'svchost.exe', 'csrss.exe', 'winlogon.exe', 'lsass.exe', 'services.exe', 'smss.exe',
    'wininit.exe', 'dwm.exe', 'conhost.exe', 'openconsole.exe', 'windowsterminal.exe', 'powershell.exe',
    'powershell_ise.exe', 'pwsh.exe', 'cmd.exe', 'taskhostw.exe', 'sihost.exe', 'ctfmon.exe',
    'runtimebroker.exe', 'searchhost.exe', 'searchapp.exe', 'searchui.exe', 'startmenuexperiencehost.exe',
    'shellexperiencehost.exe', 'textinputhost.exe', 'applicationframehost.exe', 'systemsettings.exe',
    'schtasks.exe', 'icacls.exe', 'takeown.exe', 'taskmgr.exe', 'msmpeng.exe', 'nissrv.exe', 'mpcmdrun.exe',
    'mpdefendercoreservice.exe', 'securityhealthsystray.exe', 'securityhealthservice.exe',
    'securityhealthhost.exe', 'smartscreen.exe', 'consent.exe', 'fontdrvhost.exe', 'lockapp.exe',
    'logonui.exe', 'userinit.exe', 'dllhost.exe', 'wmiprvse.exe', 'audiodg.exe', 'spoolsv.exe',
    'msedgewebview2.exe', 'trustedinstaller.exe', 'tiworker.exe', 'mousocoreworker.exe'
)
# Words he can't add: they are in almost every browser title, so every tab would close.
$script:WordStopList = @(
    'the', 'and', 'for', 'you', 'with', 'www', 'http', 'https', 'com', 'org', 'net', 'html', 'google',
    'search', 'bing', 'yahoo', 'duckduckgo', 'chrome', 'google chrome', 'edge', 'microsoft', 'microsoft edge',
    'firefox', 'mozilla', 'mozilla firefox', 'brave', 'opera', 'vivaldi', 'new tab', 'tab', 'page', 'home', 'personal'
)
# Built-in words (English only). Standard: clearly adult words and adult site names, so
# normal pages are almost never closed. Strict adds broader words.
$script:WordsStandard = @(
    'porn', 'porno', 'pornos', 'porns', 'pornography', 'pornographic', 'pornstar', 'pornstars', 'pornhub',
    'xxx', 'nsfw', 'hentai', 'xvideos', 'xhamster', 'xnxx', 'redtube', 'youporn', 'youjizz', 'spankbang',
    'brazzers', 'onlyfans', 'fansly', 'nudes', 'milf', 'milfs', 'chaturbate', 'stripchat', 'livejasmin',
    'bongacams', 'camsoda', 'rule34', 'eporner', 'tnaflix', 'camgirl', 'camgirls', 'fapello',
    'hqporner', 'porntrex', 'txxx', 'thumbzilla', 'beeg', 'tube8', 'pornpics', 'erome'
)
$script:WordsStrictExtra = @(
    # Left out on purpose (everyday meanings): naked, stripper, hookup, nipple.
    'sex', 'sexy', 'nude', 'nudity', 'boobs', 'tits', 'pussy', 'horny', 'erotic', 'erotica',
    'fetish', 'bdsm', 'striptease', 'lingerie', 'playboy', 'motherless',
    'sexting', 'anal', 'blowjob', 'handjob', 'orgasm', 'topless', 'threesome',
    'cumshot', 'camsex', 'fap', 'hot girls', 'sexy girls', 'webcam girls'
)

# Browser policies (HKLM). Removed again on uninstall.
$script:Policies = @(
    @{ Key = 'SOFTWARE\Policies\Google\Chrome';            Name = 'DnsOverHttpsMode';      Value = 'off'; Kind = 'String' },
    @{ Key = 'SOFTWARE\Policies\Google\Chrome';            Name = 'ForceGoogleSafeSearch'; Value = 1;     Kind = 'DWord' },
    @{ Key = 'SOFTWARE\Policies\Microsoft\Edge';           Name = 'DnsOverHttpsMode';      Value = 'off'; Kind = 'String' },
    @{ Key = 'SOFTWARE\Policies\Microsoft\Edge';           Name = 'ForceGoogleSafeSearch'; Value = 1;     Kind = 'DWord' },
    @{ Key = 'SOFTWARE\Policies\Microsoft\Edge';           Name = 'ForceBingSafeSearch';   Value = 2;     Kind = 'DWord' },
    @{ Key = 'SOFTWARE\Policies\BraveSoftware\Brave';      Name = 'DnsOverHttpsMode';      Value = 'off'; Kind = 'String' },
    @{ Key = 'SOFTWARE\Policies\BraveSoftware\Brave';      Name = 'ForceGoogleSafeSearch'; Value = 1;     Kind = 'DWord' },
    @{ Key = 'SOFTWARE\Policies\BraveSoftware\Brave';      Name = 'TorDisabled';           Value = 1;     Kind = 'DWord' },
    @{ Key = 'SOFTWARE\Policies\Mozilla\Firefox\DNSOverHTTPS'; Name = 'Enabled';           Value = 0;     Kind = 'DWord' },
    @{ Key = 'SOFTWARE\Policies\Mozilla\Firefox\DNSOverHTTPS'; Name = 'Locked';            Value = 1;     Kind = 'DWord' }
)

# The launcher. Shipped next to this script, and re-created in Program Files if it goes missing.
$script:BatContent = (@'
@echo off
setlocal
rem FocusGuard launcher: asks for admin rights, then opens the control panel.
if not exist "%~dp0FocusGuard.ps1" (
  echo FocusGuard.ps1 was not found next to this file.
  echo Extract the whole zip to a folder first, then run FocusGuard.bat from there.
  pause
  exit /b 1
)
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "PS=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
net session >nul 2>&1
if errorlevel 1 (
  "%PS%" -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)
start "" "%PS%" -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%~dp0FocusGuard.ps1"
'@) -replace "`r?`n", "`r`n"

$script:StepErrors = New-Object 'System.Collections.Generic.List[string]'

# ---------------------------------------------------------------- small helpers
function Get-UtcNow { [DateTime]::UtcNow }

function ConvertTo-Utc($Value) {
    if ($null -eq $Value) { return $null }
    if ($Value -is [DateTime]) { return $Value.ToUniversalTime() }
    $s = [string]$Value
    if ($s.Trim() -eq '') { return $null }
    try {
        return [DateTime]::Parse($s, [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]'AdjustToUniversal, AssumeUniversal')
    } catch { return $null }
}

# All times in this script are UTC; a time with no zone is treated as UTC too.
function ConvertTo-UtcKind([DateTime]$Time) {
    if ($Time.Kind -eq [DateTimeKind]::Unspecified) { return [DateTime]::SpecifyKind($Time, [DateTimeKind]::Utc) }
    return $Time.ToUniversalTime()
}

function Format-Utc([DateTime]$Utc) {
    (ConvertTo-UtcKind $Utc).ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture)
}

function Format-Local([DateTime]$Utc) {
    (ConvertTo-UtcKind $Utc).ToLocalTime().ToString('ddd d MMM yyyy, h:mm tt', [Globalization.CultureInfo]::InvariantCulture)
}

function Format-Remaining([TimeSpan]$Span) {
    if ($Span.TotalSeconds -le 0) { return '0m' }
    if ($Span.TotalDays -ge 1) { return ('{0}d {1}h' -f [int][Math]::Floor($Span.TotalDays), $Span.Hours) }
    if ($Span.TotalHours -ge 1) { return ('{0}h {1}m' -f $Span.Hours, $Span.Minutes) }
    return ('{0}m' -f [Math]::Max(1, $Span.Minutes))
}

# "31h 12m", "23h", "45m"
function Format-HoursLeft([TimeSpan]$Span) {
    if ($Span.TotalSeconds -le 0) { return '0m' }
    $h = [int][Math]::Floor($Span.TotalHours)
    if ($h -lt 1) { return ('{0}m' -f [Math]::Max(1, $Span.Minutes)) }
    if ($Span.Minutes -eq 0) { return ('{0}h' -f $h) }
    return ('{0}h {1}m' -f $h, $Span.Minutes)
}

function Format-Ago([TimeSpan]$Span) {
    if ($Span.TotalSeconds -lt 0) { return 'just now' }
    if ($Span.TotalSeconds -lt 90) { return ('{0} sec ago' -f [int]$Span.TotalSeconds) }
    if ($Span.TotalMinutes -lt 90) { return ('{0} min ago' -f [int]$Span.TotalMinutes) }
    return ('{0} hours ago' -f [int]$Span.TotalHours)
}

function Test-IsSystem {
    try { return ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value -eq 'S-1-5-18') } catch { return $false }
}

function Test-IsAdmin {
    $p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Write-Log([string]$Message) {
    try {
        if (-not (Test-Path -LiteralPath $script:DataDir)) { return }
        $line = '{0}  {1}' -f (Format-Utc (Get-UtcNow)), $Message
        Add-Content -LiteralPath $script:LogPath -Value $line -Encoding ASCII
        if ((Get-Item -LiteralPath $script:LogPath).Length -gt 262144) {
            $keep = Get-Content -LiteralPath $script:LogPath -Tail 400
            Set-Content -LiteralPath $script:LogPath -Value $keep -Encoding ASCII
        }
    } catch { }
}

function Invoke-Step([string]$Name, [scriptblock]$Block) {
    try { & $Block }
    catch {
        $msg = '{0}: {1}' -f $Name, $_.Exception.Message
        $script:StepErrors.Add($msg)
        Write-Log $msg
    }
}

# Runs an .exe without PowerShell 5.1 turning its stderr output into a terminating error.
function Invoke-Native([string]$Exe, [string[]]$ArgList) {
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $null = & $Exe @ArgList 2>&1; return $LASTEXITCODE }
    catch { return -1 }
    finally { $ErrorActionPreference = $old }
}

function Enable-Tls12 {
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    } catch { }
}

function Test-Domain([string]$Name) {
    if (-not $Name -or $Name.Length -gt 253) { return $false }
    return ($Name -match '^([a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?\.)+[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])$')
}

# Turns "https://www.Example.com/page" into "example.com". Returns $null if it isn't a site name.
function ConvertTo-SiteName([string]$Text) {
    if (-not $Text) { return $null }
    $s = $Text.Trim().ToLowerInvariant()
    $s = $s -replace '^[a-z][a-z0-9+.-]*://', ''
    $s = ($s -split '[/?#:]')[0]
    $s = $s -replace '^\*\.', ''
    $s = $s -replace '^www\.', ''
    $s = $s.TrimEnd('.')
    if ($script:TimeSites -contains $s) { return $null }
    if (Test-Domain $s) { return $s }
    return $null
}

function Get-SitesFromText([string]$Text) {
    $valid = New-Object 'System.Collections.Generic.List[string]'
    $invalid = New-Object 'System.Collections.Generic.List[string]'
    foreach ($tok in @(([string]$Text) -split '[\s,;]+' | Where-Object { $_ })) {
        $n = ConvertTo-SiteName $tok
        if ($n) { if (-not $valid.Contains($n)) { $valid.Add($n) } }
        else { $invalid.Add($tok) }
    }
    return [pscustomobject]@{ Valid = [string[]]$valid.ToArray(); Invalid = [string[]]$invalid.ToArray() }
}

# "Telegram", "Telegram.exe" or "C:\...\Telegram.exe" -> "telegram.exe". Returns $null if it
# isn't a program name, or if blocking it could break Windows or FocusGuard.
function ConvertTo-AppName([string]$Text) {
    if (-not $Text) { return $null }
    $s = $Text.Trim().Trim('"').Trim().Replace('/', '\')
    if (-not $s) { return $null }
    if ($s.Contains('\')) {
        if ($s -notmatch '^([a-zA-Z]:\\|\\\\)') { return $null }   # full paths only (no "..\x")
        if ($s.StartsWith($script:SysRoot.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { return $null }
        $s = $s.Substring($s.LastIndexOf('\') + 1)
    }
    $n = $s.ToLowerInvariant()
    if ($n -notmatch '\.exe$') {
        if ($n -match '\.[a-z0-9]{1,4}$') { return $null }   # another kind of file (.lnk, .bat, ...)
        $n += '.exe'
    }
    if ($n -cnotmatch '^[a-z0-9][a-z0-9 ._()+-]{0,100}\.exe$') { return $null }
    if ($n.StartsWith('focusguard') -or ($script:CriticalApps -contains $n)) { return $null }
    foreach ($dir in @($script:SysRoot, (Join-Path $script:SysRoot 'System32'), (Join-Path $script:SysRoot 'SysWOW64'))) {
        if (Test-Path -LiteralPath (Join-Path $dir $n)) { return $null }
    }
    $apps = Join-Path $script:SysRoot 'SystemApps'
    if (Test-Path -LiteralPath $apps) {
        if (@(Get-ChildItem -LiteralPath $apps -Recurse -File -Filter $n -ErrorAction SilentlyContinue).Count -gt 0) { return $null }
    }
    return $n
}

# One program per line.
function Get-AppsFromText([string]$Text) {
    $valid = New-Object 'System.Collections.Generic.List[string]'
    $invalid = New-Object 'System.Collections.Generic.List[string]'
    foreach ($line in @(([string]$Text) -split '\r?\n')) {
        $t = $line.Trim()
        if (-not $t) { continue }
        $n = ConvertTo-AppName $t
        if ($n) { if (-not $valid.Contains($n)) { $valid.Add($n) } }
        else { $invalid.Add($t) }
    }
    return [pscustomobject]@{ Valid = [string[]]$valid.ToArray(); Invalid = [string[]]$invalid.ToArray() }
}

# His own blocked words: ASCII letters and digits, single spaces between words, 3+ characters.
function ConvertTo-BlockWord([string]$Text) {
    if (-not $Text) { return $null }
    $w = ($Text.Trim().ToLowerInvariant() -replace '\s+', ' ')
    if ($w.Length -lt 3 -or $w.Length -gt 60) { return $null }
    if ($w -cnotmatch '^[a-z0-9]+( [a-z0-9]+)*$') { return $null }
    if ($script:WordStopList -contains $w) { return $null }
    return $w
}

# Words or phrases, separated by new lines or commas.
function Get-WordsFromText([string]$Text) {
    $valid = New-Object 'System.Collections.Generic.List[string]'
    $invalid = New-Object 'System.Collections.Generic.List[string]'
    foreach ($tok in @(([string]$Text) -split '[\r\n,]+')) {
        $t = $tok.Trim()
        if (-not $t) { continue }
        $w = ConvertTo-BlockWord $t
        if ($w) { if (-not $valid.Contains($w)) { $valid.Add($w) } }
        else { $invalid.Add($t) }
    }
    return [pscustomobject]@{ Valid = [string[]]$valid.ToArray(); Invalid = [string[]]$invalid.ToArray() }
}

# "Hot-Girls | Site" -> " hot girls site ", so words only match whole ("Sussex" never matches "sex").
function ConvertTo-TitleKey([string]$Title) {
    $t = ([string]$Title).ToLowerInvariant() -creplace '[^a-z0-9]+', ' '
    return ' ' + $t.Trim() + ' '
}

function Find-BlockedWord([string]$Title, [string[]]$Words) {
    if (-not $Title) { return $null }
    $key = ConvertTo-TitleKey $Title
    foreach ($w in @($Words)) {
        if ($w -and $key.Contains(' ' + $w + ' ')) { return $w }
    }
    return $null
}

# Built-in words for the level, plus his own.
function Get-BlockWords($State) {
    $list = New-Object 'System.Collections.Generic.List[string]'
    Add-UniqueText $list $script:WordsStandard
    if ($State.Level -eq 'Strict') { Add-UniqueText $list $script:WordsStrictExtra }
    Add-UniqueText $list $State.BlockedWords
    return ,([string[]]$list.ToArray())
}

# Should this program be closed? Only for the protected accounts, and never anything in
# the Windows folder, on the critical list, or FocusGuard itself. Strict also closes Tor Browser.
function Test-AppBlocked([string]$ExeName, [string]$ExePath, [string]$OwnerSid, $State) {
    if (-not $ExeName -or -not $OwnerSid) { return $false }
    if (@($State.ProtectedUsers) -notcontains $OwnerSid) { return $false }
    $n = $ExeName.Trim().ToLowerInvariant()
    if (-not $n.EndsWith('.exe')) { $n += '.exe' }
    if ($n.StartsWith('focusguard') -or ($script:CriticalApps -contains $n)) { return $false }
    if ($ExePath) {
        if ($ExePath.StartsWith($script:SysRoot.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { return $false }
        if ($State.Level -eq 'Strict' -and $ExePath.IndexOf('\Tor Browser\', [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
    }
    return (@($State.BlockedApps) -contains $n)
}

# The blocked word in a browser's window title, or $null. $Words: the list to use
# (the helper passes its cached list); default: Get-BlockWords.
function Get-WordHit([string]$ProcessName, [string]$Title, $State, [string[]]$Words = $null) {
    if (-not $ProcessName -or -not $Title) { return $null }
    $p = $ProcessName.ToLowerInvariant()
    if ($p.EndsWith('.exe')) { $p = $p.Substring(0, $p.Length - 4) }
    if ($script:BrowserProcs -notcontains $p) { return $null }
    if ($null -eq $Words) { $Words = Get-BlockWords $State }
    return (Find-BlockedWord $Title $Words)
}

# ---------------------------------------------------------------- registry
function Open-HKLM([string]$SubKey, [bool]$Write) {
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
    if ($Write) { return $base.CreateSubKey($SubKey) }
    return $base.OpenSubKey($SubKey)
}

function Get-RegValue([string]$Name) {
    try {
        $k = Open-HKLM $script:RegSub $false
        if ($k) { $v = $k.GetValue($Name); $k.Close(); return $v }
    } catch { }
    return $null
}

function Set-RegValue([string]$Name, [string]$Value) {
    try {
        $k = Open-HKLM $script:RegSub $true
        $k.SetValue($Name, $Value, [Microsoft.Win32.RegistryValueKind]::String)
        $k.Close()
    } catch { Write-Log "registry write failed ($Name): $($_.Exception.Message)" }
}

# ---------------------------------------------------------------- scheduled tasks
function Get-TaskService {
    $svc = New-Object -ComObject 'Schedule.Service'
    $svc.Connect()
    return $svc
}

# Each guard task runs every 2 minutes; the two are offset by 1 minute, so one of them runs every minute.
function Get-TaskXml([string]$ScriptPath, [string]$Description, [string]$StartTime = '00:00:00', [switch]$NoTriggers) {
    $ps = Join-Path $script:SysRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $host_ = Join-Path $script:SysRoot 'System32\conhost.exe'
    $taskArgs = '--headless "{1}" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" -Mode Enforce' -f $ScriptPath, $ps
    $triggers = ''
    if (-not $NoTriggers) {
        $triggers = @"
  <Triggers>
    <BootTrigger>
      <Enabled>true</Enabled>
    </BootTrigger>
    <TimeTrigger>
      <Repetition>
        <Interval>PT2M</Interval>
        <StopAtDurationEnd>false</StopAtDurationEnd>
      </Repetition>
      <StartBoundary>2020-01-01T$StartTime</StartBoundary>
      <Enabled>true</Enabled>
    </TimeTrigger>
  </Triggers>
"@
    }
    return @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Author>FocusGuard</Author>
    <Description>$([Security.SecurityElement]::Escape($Description))</Description>
  </RegistrationInfo>
$triggers
  <Principals>
    <Principal id="Author">
      <UserId>S-1-5-18</UserId>
      <RunLevel>HighestAvailable</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <AllowHardTerminate>true</AllowHardTerminate>
    <StartWhenAvailable>true</StartWhenAvailable>
    <RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>
    <IdleSettings>
      <StopOnIdleEnd>false</StopOnIdleEnd>
      <RestartOnIdle>false</RestartOnIdle>
    </IdleSettings>
    <AllowStartOnDemand>true</AllowStartOnDemand>
    <Enabled>true</Enabled>
    <Hidden>false</Hidden>
    <RunOnlyIfIdle>false</RunOnlyIfIdle>
    <WakeToRun>false</WakeToRun>
    <ExecutionTimeLimit>PT10M</ExecutionTimeLimit>
    <Priority>7</Priority>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>$([Security.SecurityElement]::Escape($host_))</Command>
      <Arguments>$([Security.SecurityElement]::Escape($taskArgs))</Arguments>
    </Exec>
  </Actions>
</Task>
"@
}

function Register-GuardTask([string]$Name, [string]$Xml, [bool]$Protect) {
    $root = (Get-TaskService).GetFolder('\')
    # 6 = create or update, 5 = run as a service account (SYSTEM)
    if ($Protect) {
        try { [void]$root.RegisterTask($Name, $Xml, 6, 'SYSTEM', $null, 5, $script:TaskSddl); return }
        catch { Write-Log "protected task registration failed for ${Name}, using default permissions: $($_.Exception.Message)" }
    }
    [void]$root.RegisterTask($Name, $Xml, 6, 'SYSTEM', $null, 5, $null)
}

# ---- helper task: one per protected account, runs in that account's session
function Get-HelperTaskName([int]$Index) {
    if ($Index -le 0) { return 'FocusGuard Helper' }
    return ('FocusGuard Helper {0}' -f ($Index + 1))
}

function Get-HelperTaskDescription([string]$Sid) {
    'Closes blocked apps and pages for one Windows account. Part of FocusGuard. user={0}' -f $Sid
}

# At logon and every minute; IgnoreNew + no time limit = one helper that keeps running,
# and is started again within a minute if it's ended.
function Get-HelperTaskXml([string]$ScriptPath, [string]$UserSid) {
    $ps = Join-Path $script:SysRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $host_ = Join-Path $script:SysRoot 'System32\conhost.exe'
    $taskArgs = '--headless "{1}" -NoProfile -NonInteractive -ExecutionPolicy Bypass -STA -File "{0}" -Mode Helper' -f $ScriptPath, $ps
    $sid = [Security.SecurityElement]::Escape($UserSid)
    return @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Author>FocusGuard</Author>
    <Description>$([Security.SecurityElement]::Escape((Get-HelperTaskDescription $UserSid)))</Description>
  </RegistrationInfo>
  <Triggers>
    <LogonTrigger>
      <Enabled>true</Enabled>
      <UserId>$sid</UserId>
    </LogonTrigger>
    <TimeTrigger>
      <Repetition>
        <Interval>PT1M</Interval>
        <StopAtDurationEnd>false</StopAtDurationEnd>
      </Repetition>
      <StartBoundary>2020-01-01T00:00:30</StartBoundary>
      <Enabled>true</Enabled>
    </TimeTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author">
      <UserId>$sid</UserId>
      <LogonType>InteractiveToken</LogonType>
      <RunLevel>LeastPrivilege</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <AllowHardTerminate>true</AllowHardTerminate>
    <StartWhenAvailable>true</StartWhenAvailable>
    <RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>
    <IdleSettings>
      <StopOnIdleEnd>false</StopOnIdleEnd>
      <RestartOnIdle>false</RestartOnIdle>
    </IdleSettings>
    <AllowStartOnDemand>true</AllowStartOnDemand>
    <Enabled>true</Enabled>
    <Hidden>false</Hidden>
    <RunOnlyIfIdle>false</RunOnlyIfIdle>
    <WakeToRun>false</WakeToRun>
    <ExecutionTimeLimit>PT0S</ExecutionTimeLimit>
    <Priority>5</Priority>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>$([Security.SecurityElement]::Escape($host_))</Command>
      <Arguments>$([Security.SecurityElement]::Escape($taskArgs))</Arguments>
    </Exec>
  </Actions>
</Task>
"@
}

# 3 = interactive token (runs only while that account is signed in, in its session).
# Tries with the account and the protective permissions first, then falls back.
function Register-HelperTask([string]$Name, [string]$Xml, [string]$Sid) {
    $root = (Get-TaskService).GetFolder('\')
    foreach ($t in @(@($Sid, $script:TaskSddl), @($null, $script:TaskSddl), @($Sid, $null), @($null, $null))) {
        try { [void]$root.RegisterTask($Name, $Xml, 6, $t[0], $null, 3, $t[1]); return $true }
        catch { $last = $_.Exception.Message }
    }
    Write-Log ("helper task could not be registered: {0}: {1}" -f $Name, $last)
    return $false
}

function Get-TaskDescription($State) {
    'Keeps adult websites blocked until the lock date. Part of FocusGuard. lock={0};level={1};delay={2}' -f (Format-Utc $State.UnlockUtc), $State.Level, [int]$State.DelayHours
}

# The lock copy kept in a guard task's description. It doesn't hold the turn-off request.
function ConvertFrom-TaskDescription([string]$Desc) {
    if ($Desc -match 'lock=(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ);level=(\w+)(;delay=(\d{1,4}))?') {
        $delay = 0
        if ($Matches[4]) { $delay = [int]$Matches[4] }
        return [pscustomobject]@{ Unlock = ConvertTo-Utc $Matches[1]; Level = $Matches[2]; Sites = @(); Apps = @(); Words = @(); Users = @()
                                  Installed = $null; Delay = $delay; PendingKnown = $false; Pending = $null }
    }
    return $null
}

function Ensure-Tasks($State) {
    $desc = Get-TaskDescription $State
    $root = (Get-TaskService).GetFolder('\')
    $defs = @(
        @{ Name = $script:TaskMain;  Script = $script:AppScript;  Start = '00:00:00' },
        @{ Name = $script:TaskWatch; Script = $script:DataScript; Start = '00:01:00' }
    )
    foreach ($d in $defs) {
        $ok = $false
        try {
            $t = $root.GetTask($d.Name)
            $argsOk = $false
            foreach ($a in $t.Definition.Actions) {
                # --headless: tasks from older builds ran powershell.exe directly (a window showed up).
                if ([string]$a.Arguments -and ([string]$a.Arguments).IndexOf('--headless', [StringComparison]::OrdinalIgnoreCase) -ge 0 -and ([string]$a.Arguments).IndexOf('"' + $d.Script + '"', [StringComparison]::OrdinalIgnoreCase) -ge 0) { $argsOk = $true }
            }
            $ok = $t.Enabled -and $argsOk -and ($t.Definition.RegistrationInfo.Description -eq $desc)
        } catch { $ok = $false }
        if (-not $ok) {
            Register-GuardTask $d.Name (Get-TaskXml -ScriptPath $d.Script -Description $desc -StartTime $d.Start) $true
            Write-Log "guard task (re)registered: $($d.Name)"
        }
    }
    $i = 0
    foreach ($sid in @($State.ProtectedUsers | Where-Object { $_ })) {
        $name = Get-HelperTaskName $i
        $i++
        $ok = $false
        try {
            $t = $root.GetTask($name)
            $argsOk = $false
            foreach ($a in $t.Definition.Actions) {
                if (([string]$a.Arguments) -like ('*--headless*"' + $script:AppScript + '" -Mode Helper')) { $argsOk = $true }
            }
            $ok = $t.Enabled -and $argsOk -and ($t.Definition.RegistrationInfo.Description -eq (Get-HelperTaskDescription $sid))
        } catch { $ok = $false }
        if (-not $ok) {
            if (Register-HelperTask $name (Get-HelperTaskXml $script:AppScript $sid) $sid) { Write-Log "helper task (re)registered: $name" }
        }
    }
}

# WQL filter for the guard's backup app check, or $null when there's nothing to check.
function Get-AppProcessFilter($State) {
    if (@($State.ProtectedUsers | Where-Object { $_ }).Count -eq 0) { return $null }
    $names = New-Object 'System.Collections.Generic.List[string]'
    foreach ($a in @($State.BlockedApps)) {
        $n = ([string]$a).ToLowerInvariant()
        if ($n -cmatch '^[a-z0-9][a-z0-9 ._()+-]{0,100}\.exe$' -and -not $names.Contains($n)) { $names.Add($n) }
    }
    if ($State.Level -eq 'Strict' -and -not $names.Contains('firefox.exe')) { $names.Add('firefox.exe') }   # Tor Browser
    if ($names.Count -eq 0) { return $null }
    return ((@($names) | ForEach-Object { "Name='$_'" }) -join ' OR ')
}

# Backup for the helper (the guard runs it as SYSTEM every minute): closes blocked programs
# of the protected accounts, also ones run as administrator. Never other accounts' programs.
function Stop-BlockedApps($State) {
    $filter = Get-AppProcessFilter $State
    if (-not $filter) { return }
    foreach ($p in @(Get-CimInstance -ClassName Win32_Process -Filter $filter -ErrorAction SilentlyContinue)) {
        $owner = $null
        try { $owner = [string](Invoke-CimMethod -InputObject $p -MethodName GetOwnerSid -ErrorAction Stop).Sid } catch { }
        if (Test-AppBlocked ([string]$p.Name) ([string]$p.ExecutablePath) $owner $State) {
            try { Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop; Write-Log "closed blocked program $($p.Name)" } catch { }
        }
    }
}

# Ends running helpers (any account). Used by uninstall.
function Stop-Helpers {
    try {
        foreach ($p in @(Get-CimInstance -ClassName Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue)) {
            if ([string]$p.CommandLine -like '*-Mode Helper*') { try { Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop } catch { } }
        }
    } catch { }
}

# Helper heartbeat: the helper touches beat\helper-<SID>.txt every few seconds.
function Get-HelperBeatPath([string]$Sid) { return (Join-Path $script:BeatDir ('helper-' + $Sid + '.txt')) }

function Get-HelperBeat([string]$Sid) {
    try {
        $f = Get-HelperBeatPath $Sid
        if (Test-Path -LiteralPath $f) { return [IO.File]::GetLastWriteTimeUtc($f) }
    } catch { }
    return $null
}

# A helper that has run for a while but hasn't answered lately is stuck or suspended.
function Test-HelperStale($BeatUtc, [DateTime]$StartedUtc, [DateTime]$NowUtc) {
    if (($NowUtc - $StartedUtc).TotalSeconds -lt $script:HelperStaleSec) { return $false }
    if ($null -eq $BeatUtc) { return $true }
    return (($NowUtc - [DateTime]$BeatUtc).TotalSeconds -gt $script:HelperStaleSec)
}

function Format-HelperState($BeatUtc, [DateTime]$NowUtc) {
    if ($null -eq $BeatUtc) { return 'not running (starts again within a minute)' }
    if (($NowUtc - [DateTime]$BeatUtc).TotalSeconds -le $script:HelperStaleSec) { return 'running' }
    return 'not answering (restarts within 2 minutes)'
}

# Ends helpers of the protected accounts that stopped answering (suspended in Resource
# Monitor, hung). The helper task then starts a fresh one.
function Stop-StaleHelpers($State) {
    $now = Get-UtcNow
    foreach ($p in @(Get-CimInstance -ClassName Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue)) {
        if ([string]$p.CommandLine -notlike '*-Mode Helper*') { continue }
        $sid = $null
        try { $sid = ([string](Invoke-CimMethod -InputObject $p -MethodName GetOwnerSid -ErrorAction Stop).Sid).ToUpperInvariant() } catch { continue }
        if (@($State.ProtectedUsers) -notcontains $sid) { continue }
        $started = $now
        try { $started = ([DateTime]$p.CreationDate).ToUniversalTime() } catch { }
        if (Test-HelperStale (Get-HelperBeat $sid) $started $now) {
            try { Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop; Write-Log 'ended a helper that stopped answering' } catch { }
        }
    }
}

# Called last in a guard run: this run may itself be the repair task, and Windows
# may stop a task's process when the task is deleted.
function Remove-RepairTask {
    try { (Get-TaskService).GetFolder('\').DeleteTask($script:TaskRepair, 0) } catch { }
}

# Starts a guard run now. If the guard tasks are gone, a one-off SYSTEM task does it (and restores them).
function Start-Enforcer {
    $root = (Get-TaskService).GetFolder('\')
    foreach ($n in @($script:TaskMain, $script:TaskWatch)) {
        try { [void]$root.GetTask($n).Run($null); return $true } catch { }
    }
    $scriptPath = @($script:AppScript, $script:DataScript, $PSCommandPath) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    $xml = Get-TaskXml -ScriptPath $scriptPath -Description 'FocusGuard one-off repair run' -NoTriggers
    [void]$root.RegisterTask($script:TaskRepair, $xml, 6, 'SYSTEM', $null, 5, $null)
    [void]$root.GetTask($script:TaskRepair).Run($null)
    return $true
}

# ---------------------------------------------------------------- state
# The lock is stored in three places (config file, registry, task descriptions).
# The latest date, strictest level and longest delay always win, and lists are
# joined, so editing one copy changes nothing.
function Add-UniqueText($List, $Items, [switch]$Upper) {
    foreach ($i in @($Items)) {
        if ($null -eq $i) { continue }
        $s = ([string]$i).Trim()
        if ($Upper) { $s = $s.ToUpperInvariant() } else { $s = $s.ToLowerInvariant() }
        if ($s -and -not $List.Contains($s)) { $List.Add($s) }
    }
}

# Each copy: Unlock, Level, Sites, Apps, Words, Users, Installed, Delay, PendingKnown, Pending.
# A turn-off request (Pending) counts only if every copy that stores one (config and
# registry, PendingKnown) has it; if they disagree, the later start wins.
function Merge-States([object[]]$Copies) {
    $unlock = $null; $level = 'Standard'; $inst = $null; $delay = 0
    $pending = $null; $pendingNone = $false
    $sites = New-Object 'System.Collections.Generic.List[string]'
    $apps  = New-Object 'System.Collections.Generic.List[string]'
    $words = New-Object 'System.Collections.Generic.List[string]'
    $users = New-Object 'System.Collections.Generic.List[string]'
    $schedules = New-Object 'System.Collections.Generic.List[string]'
    $schedSites = New-Object 'System.Collections.Generic.List[string]'
    foreach ($x in @($Copies)) {
        if ($null -eq $x -or -not $x.Unlock) { continue }
        if ($null -eq $unlock -or $x.Unlock -gt $unlock) { $unlock = $x.Unlock }
        if ($x.Level -eq 'Strict') { $level = 'Strict' }
        $d = 0
        try { $d = [int]$x.Delay } catch { }
        if ($d -gt $delay) { $delay = $d }
        Add-UniqueText $sites $x.Sites
        Add-UniqueText $apps $x.Apps
        Add-UniqueText $words $x.Words
        Add-UniqueText $users $x.Users -Upper
        Add-UniqueText $schedules $x.Schedules
        Add-UniqueText $schedSites $x.ScheduleSites
        if ($x.Installed -and ($null -eq $inst -or $x.Installed -lt $inst)) { $inst = $x.Installed }
        if ($x.PendingKnown -eq $true) {
            if ($null -eq $x.Pending) { $pendingNone = $true }
            elseif ($null -eq $pending -or $x.Pending -gt $pending) { $pending = $x.Pending }
        }
    }
    if ($null -eq $unlock) { return $null }
    if ($delay -gt $script:MaxDelayHours) { $delay = $script:MaxDelayHours }
    if ($pendingNone) { $pending = $null }
    return [pscustomobject]@{
        UnlockUtc = $unlock; Level = $level; ExtraSites = [string[]]$sites.ToArray(); InstalledUtc = $inst
        DelayHours = $delay; PendingStartUtc = $pending
        BlockedApps = [string[]]$apps.ToArray(); BlockedWords = [string[]]$words.ToArray(); ProtectedUsers = [string[]]$users.ToArray()
        Schedules = [string[]]$schedules.ToArray(); ScheduleSites = [string[]]$schedSites.ToArray()
    }
}

function Read-State {
    $c = New-Object 'System.Collections.Generic.List[object]'
    try {
        if (Test-Path -LiteralPath $script:ConfigPath) {
            $j = [IO.File]::ReadAllText($script:ConfigPath) | ConvertFrom-Json
            $c.Add([pscustomobject]@{ Unlock = ConvertTo-Utc $j.UnlockUtc; Level = [string]$j.Level; Sites = $j.ExtraSites
                                      Apps = $j.BlockedApps; Words = $j.BlockedWords; Users = $j.ProtectedUsers
                                      Schedules = $j.Schedules; ScheduleSites = $j.ScheduleSites
                                      Installed = ConvertTo-Utc $j.InstalledUtc; Delay = $j.DelayHours
                                      PendingKnown = $true; Pending = ConvertTo-Utc $j.PendingStartUtc })
        }
    } catch { }
    try {
        $k = Open-HKLM $script:RegSub $false
        if ($k) {
            $c.Add([pscustomobject]@{ Unlock = ConvertTo-Utc $k.GetValue('UnlockUtc'); Level = [string]$k.GetValue('Level'); Sites = $k.GetValue('ExtraSites')
                                      Apps = $k.GetValue('BlockedApps'); Words = $k.GetValue('BlockedWords'); Users = $k.GetValue('ProtectedUsers')
                                      Schedules = $k.GetValue('Schedules'); ScheduleSites = $k.GetValue('ScheduleSites')
                                      Installed = ConvertTo-Utc $k.GetValue('InstalledUtc'); Delay = $k.GetValue('DelayHours')
                                      PendingKnown = $true; Pending = ConvertTo-Utc $k.GetValue('PendingStartUtc') })
            $k.Close()
        }
    } catch { }
    try {
        $root = (Get-TaskService).GetFolder('\')
        foreach ($n in @($script:TaskMain, $script:TaskWatch)) {
            try {
                $x = ConvertFrom-TaskDescription ([string]$root.GetTask($n).Definition.RegistrationInfo.Description)
                if ($x) { $c.Add($x) }
            } catch { }
        }
    } catch { }
    return (Merge-States $c.ToArray())
}

function Save-State($State) {
    $sites = [string[]]@($State.ExtraSites | Where-Object { $_ })
    $apps  = [string[]]@($State.BlockedApps | Where-Object { $_ })
    $words = [string[]]@($State.BlockedWords | Where-Object { $_ })
    $users = [string[]]@($State.ProtectedUsers | Where-Object { $_ })
    $schedules = [string[]]@($State.Schedules | Where-Object { $_ })
    $schedSites = [string[]]@($State.ScheduleSites | Where-Object { $_ })
    $obj = [ordered]@{
        UnlockUtc       = Format-Utc $State.UnlockUtc
        Level           = [string]$State.Level
        ExtraSites      = $sites
        InstalledUtc    = $(if ($State.InstalledUtc) { Format-Utc $State.InstalledUtc } else { '' })
        DelayHours      = [int]$State.DelayHours
        PendingStartUtc = $(if ($State.PendingStartUtc) { Format-Utc $State.PendingStartUtc } else { '' })
        BlockedApps     = $apps
        BlockedWords    = $words
        ProtectedUsers  = $users
        Schedules       = $schedules
        ScheduleSites   = $schedSites
        Version         = $script:Version
    }
    $json = $obj | ConvertTo-Json
    try {
        $old = $null
        if (Test-Path -LiteralPath $script:ConfigPath) { $old = [IO.File]::ReadAllText($script:ConfigPath) }
        if ($old -ne $json) { [IO.File]::WriteAllText($script:ConfigPath, $json, [Text.Encoding]::ASCII) }
    } catch { Write-Log "config write failed: $($_.Exception.Message)" }
    try {
        $k = Open-HKLM $script:RegSub $true
        $k.SetValue('UnlockUtc', $obj.UnlockUtc, [Microsoft.Win32.RegistryValueKind]::String)
        $k.SetValue('Level', $obj.Level, [Microsoft.Win32.RegistryValueKind]::String)
        $k.SetValue('ExtraSites', $sites, [Microsoft.Win32.RegistryValueKind]::MultiString)
        $k.SetValue('DelayHours', [string]$obj.DelayHours, [Microsoft.Win32.RegistryValueKind]::String)
        $k.SetValue('PendingStartUtc', $obj.PendingStartUtc, [Microsoft.Win32.RegistryValueKind]::String)
        $k.SetValue('BlockedApps', $apps, [Microsoft.Win32.RegistryValueKind]::MultiString)
        $k.SetValue('BlockedWords', $words, [Microsoft.Win32.RegistryValueKind]::MultiString)
        $k.SetValue('ProtectedUsers', $users, [Microsoft.Win32.RegistryValueKind]::MultiString)
        $k.SetValue('Schedules', $schedules, [Microsoft.Win32.RegistryValueKind]::MultiString)
        $k.SetValue('ScheduleSites', $schedSites, [Microsoft.Win32.RegistryValueKind]::MultiString)
        if ($obj.InstalledUtc) { $k.SetValue('InstalledUtc', $obj.InstalledUtc, [Microsoft.Win32.RegistryValueKind]::String) }
        $k.Close()
    } catch { Write-Log "registry state write failed: $($_.Exception.Message)" }
}

function Read-Status {
    try {
        if (Test-Path -LiteralPath $script:StatusPath) { return ([IO.File]::ReadAllText($script:StatusPath) | ConvertFrom-Json) }
    } catch { }
    return $null
}

# $ClockOffsetSec: internet time minus PC time, when this run checked it (the panel uses it).
function Write-Status($State, [string]$Message, $ClockOffsetSec = $null) {
    $prev = Read-Status
    if ($null -eq $ClockOffsetSec -and $prev -and $null -ne $prev.ClockOffsetSec) { $ClockOffsetSec = $prev.ClockOffsetSec }
    $o = [ordered]@{
        LastRunUtc = Format-Utc (Get-UtcNow)
        UnlockUtc  = Format-Utc $State.UnlockUtc
        Level      = [string]$State.Level
        Message    = $(if ($Message) { $Message } elseif ($prev) { [string]$prev.Message } else { '' })
        MessageUtc = $(if ($Message) { Format-Utc (Get-UtcNow) } elseif ($prev) { [string]$prev.MessageUtc } else { '' })
        Version    = $script:Version
        ClockOffsetSec = $(if ($null -ne $ClockOffsetSec) { [int]$ClockOffsetSec } else { $null })
    }
    try { [IO.File]::WriteAllText($script:StatusPath, ($o | ConvertTo-Json), [Text.Encoding]::ASCII) } catch { }
}

# ---------------------------------------------------------------- time delay
# Time-delay lock: turning FocusGuard off needs a request, then a wait of DelayHours,
# then a confirm within ConfirmHours. 'None' | 'Waiting' | 'Ready' | 'Expired'.
function Get-DelayStatus($State, [DateTime]$NowUtc) {
    if ([int]$State.DelayHours -le 0 -or $null -eq $State.PendingStartUtc) { return 'None' }
    $ready = ([DateTime]$State.PendingStartUtc).AddHours([int]$State.DelayHours)
    if ($NowUtc -lt $ready) { return 'Waiting' }
    if ($NowUtc -lt $ready.AddHours($script:ConfirmHours)) { return 'Ready' }
    return 'Expired'
}

# $NetUtc is internet time ($null when offline), never the PC clock.
function Test-RemovalAllowed($State, $NetUtc) {
    if ($null -eq $NetUtc) { return $false }
    if ($NetUtc -lt $State.UnlockUtc) { return $false }
    if ([int]$State.DelayHours -le 0) { return $true }
    return ((Get-DelayStatus $State $NetUtc) -eq 'Ready')
}

# Why turning it off was refused, in plain words.
function Get-RemovalMessage($State, $NetUtc) {
    if ($null -eq $NetUtc) { return "Couldn't turn off FocusGuard: no internet to check the real time. Connect and try again." }
    if ($NetUtc -lt $State.UnlockUtc) { return ('Still locked until ' + (Format-Local $State.UnlockUtc) + '.') }
    switch (Get-DelayStatus $State $NetUtc) {
        'None'    { if ([int]$State.DelayHours -gt 0) { return 'Start the turn-off wait first.' } }
        'Waiting' {
            $left = ([DateTime]$State.PendingStartUtc).AddHours([int]$State.DelayHours) - $NetUtc
            return ('Still waiting: ' + (Format-HoursLeft $left) + ' left.')
        }
        'Expired' { return 'That request ran out. Ask again to start a new wait.' }
    }
    return ''
}

# A turn-off request that wasn't confirmed in time ends by itself. The guard passes internet
# time, so a wrong PC clock can't end it early. Returns $true if it was cleared.
function Clear-ExpiredRequest($State, [DateTime]$NowUtc) {
    if ((Get-DelayStatus $State $NowUtc) -ne 'Expired') { return $false }
    $State.PendingStartUtc = $null
    return $true
}

# Who may leave a request: the inbox is writable by signed-in users (their heartbeat lives in
# beat\ now, but a stale ACL must not reopen the hole), so a request counts only if an
# administrator or SYSTEM owns the file. Anything else is ignored. Any error means ignored.
function Test-RequestWriterTrusted([string]$Path) {
    try {
        $owner = [IO.File]::GetAccessControl($Path).GetOwner([Security.Principal.SecurityIdentifier]).Value
        return (@('S-1-5-32-544', 'S-1-5-18') -contains $owner)
    } catch { return $false }
}

# Requests from the control panel. Only ever make the lock longer or stricter;
# the one exception is starting or cancelling a turn-off wait (time-delay lock).
# $NetTime gives internet time (a parameter so the tests can fake it).
function Invoke-Inbox($State, [scriptblock]$NetTime = { Get-NetworkUtc }) {
    $res = [pscustomobject]@{ Uninstall = $false; Messages = (New-Object 'System.Collections.Generic.List[string]') }
    $files = @(Get-ChildItem -LiteralPath $script:InboxDir -Filter 'request-*.json' -ErrorAction SilentlyContinue)
    foreach ($f in $files) {
        $trusted = Test-RequestWriterTrusted $f.FullName
        $r = $null
        if ($trusted) { try { $r = [IO.File]::ReadAllText($f.FullName) | ConvertFrom-Json } catch { } }
        try { Remove-Item -LiteralPath $f.FullName -Force } catch { }
        if (-not $trusted) { Write-Log "ignored a request not written by an administrator: $($f.Name)"; continue }
        if (-not $r) { continue }

        $ext = ConvertTo-Utc $r.ExtendToUtc
        if ($ext -and [int]$State.DelayHours -le 0) {   # a time-delay lock has no end date to extend
            $cap = (Get-UtcNow).AddDays($script:MaxDays + 1)
            if ($ext -gt $cap) { $ext = $cap }
            if ($ext -gt $State.UnlockUtc) {
                $State.UnlockUtc = $ext
                $res.Messages.Add('Lock extended until ' + (Format-Local $ext) + '.')
            }
        }
        if ([string]$r.Level -eq 'Strict' -and $State.Level -ne 'Strict') {
            $State.Level = 'Strict'
            $res.Messages.Add('Switched to Strict.')
        }
        $current = @($State.ExtraSites)
        $added = New-Object 'System.Collections.Generic.List[string]'
        foreach ($s in @($r.AddSites | Where-Object { $_ })) {
            $n = ConvertTo-SiteName ([string]$s)
            if ($n -and ($current -notcontains $n) -and -not $added.Contains($n)) { $added.Add($n) }
        }
        if ($added.Count -gt 0) {
            $State.ExtraSites = [string[]](@($current) + $added.ToArray())
            $res.Messages.Add('Now also blocking ' + ($added.ToArray() -join ', ') + '.')
        }

        $current = @($State.BlockedApps)
        $added = New-Object 'System.Collections.Generic.List[string]'
        foreach ($a in @($r.AddApps | Where-Object { $_ })) {
            $n = ConvertTo-AppName ([string]$a)
            if ($n -and ($current -notcontains $n) -and -not $added.Contains($n)) { $added.Add($n) }
        }
        if ($added.Count -gt 0) {
            $State.BlockedApps = [string[]](@($current) + $added.ToArray())
            $res.Messages.Add('Now also blocking these apps: ' + ($added.ToArray() -join ', ') + '.')
        }
        $current = @($State.BlockedWords)
        $added = New-Object 'System.Collections.Generic.List[string]'
        foreach ($w in @($r.AddWords | Where-Object { $_ })) {
            $n = ConvertTo-BlockWord ([string]$w)
            if ($n -and ($current -notcontains $n) -and -not $added.Contains($n)) { $added.Add($n) }
        }
        if ($added.Count -gt 0) {
            $State.BlockedWords = [string[]](@($current) + $added.ToArray())
            $res.Messages.Add('Now also blocking these words: ' + ($added.ToArray() -join ', ') + '.')
        }

        # Scheduled blocking: windows and schedule sites can only be added (capped).
        $current = @($State.Schedules)
        $added = New-Object 'System.Collections.Generic.List[string]'
        foreach ($s in @($r.AddSchedules | Where-Object { $_ })) {
            $n = ConvertTo-ScheduleWindow ([string]$s)
            if ($n -and ($current -notcontains $n) -and -not $added.Contains($n)) { $added.Add($n) }
        }
        $room = [Math]::Max(0, $script:MaxSchedules - $current.Count)
        $take = @($added.ToArray() | Select-Object -First $room)
        if ($take.Count -gt 0) {
            $State.Schedules = [string[]](@($current) + $take)
            $res.Messages.Add('Schedule added: ' + ($take -join ', ') + '.')
        }
        $current = @($State.ScheduleSites)
        $added = New-Object 'System.Collections.Generic.List[string]'
        foreach ($s in @($r.AddScheduleSites | Where-Object { $_ })) {
            $n = ConvertTo-SiteName ([string]$s)
            if ($n -and ($current -notcontains $n) -and -not $added.Contains($n)) { $added.Add($n) }
        }
        if ($added.Count -gt 0) {
            $State.ScheduleSites = [string[]](@($current) + $added.ToArray())
            $res.Messages.Add('Scheduled sites now: ' + ($added.ToArray() -join ', ') + '.')
        }

        # Time-delay lock only (a date lock never turns into a delay lock).
        if ([int]$State.DelayHours -gt 0) {
            $h = 0
            try { $h = [int]$r.DelayHours } catch { }
            if ($h -gt $script:MaxDelayHours) { $h = $script:MaxDelayHours }
            if ($h -gt [int]$State.DelayHours) {
                $State.DelayHours = $h
                $res.Messages.Add(('Turning it off now takes {0} hours.' -f $h))
            }
            if ($r.CancelDelay -eq $true) {
                if ($null -ne $State.PendingStartUtc) {
                    $State.PendingStartUtc = $null
                    $res.Messages.Add('Turn-off request cancelled.')
                } else { $res.Messages.Add('There was no turn-off request.') }
            }
            if ($r.StartDelay -eq $true) {
                $net = & $NetTime
                if ($null -eq $net) {
                    $res.Messages.Add('Connect to the internet to start the wait.')
                } elseif ($null -eq $State.PendingStartUtc -or (Get-DelayStatus $State $net) -eq 'Expired') {
                    $State.PendingStartUtc = $net
                    $res.Messages.Add('Turn-off wait started. You can turn it off from ' + (Format-Local $net.AddHours([int]$State.DelayHours)) + '.')
                } else { $res.Messages.Add('A turn-off wait is already running.') }
            }
        }
        # TEST BUILD ONLY (ignored in the release build): switch all blocking off or on.
        if ($r.TestBlocking -eq 'off' -or $r.TestBlocking -eq 'on') {
            if ($script:TestBuild) {
                Set-TestBlocking ($r.TestBlocking -eq 'off')
                $res.Messages.Add('TEST BUILD: blocking is now ' + $(if ($r.TestBlocking -eq 'off') { 'OFF' } else { 'ON' }) + '.')
            }
        }
        if ($r.Uninstall -eq $true) { $res.Uninstall = $true }
    }
    return $res
}

# Real date from web servers (HTTPS "Date" header), so a changed PC clock doesn't unlock anything.
function Get-NetworkUtc {
    Enable-Tls12
    foreach ($u in @('https://www.google.com/', 'https://www.microsoft.com/', 'https://www.cloudflare.com/', 'https://github.com/')) {
        try {
            $req = [System.Net.HttpWebRequest]::Create($u)
            $req.Method = 'HEAD'
            $req.Timeout = 10000
            $req.AllowAutoRedirect = $false
            $req.UserAgent = 'FocusGuard/1.0'
            $resp = $null
            try { $resp = $req.GetResponse() }
            catch {
                $ex = $_.Exception
                while ($ex -and -not ($ex -is [System.Net.WebException])) { $ex = $ex.InnerException }
                if ($ex) { $resp = $ex.Response }
            }
            if ($resp) {
                $d = $resp.Headers['Date']
                $resp.Close()
                $t = ConvertTo-Utc $d
                if ($t -and $t.Year -ge 2024) { return $t }
            }
        } catch { }
    }
    return $null
}

# ---------------------------------------------------------------- files and lock-down
function Ensure-Files {
    foreach ($dir in @($script:AppDir, $script:DataDir, $script:InboxDir, $script:BeatDir, $script:UpdateDir)) {
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    }
    $self = $PSCommandPath
    $selfHash = (Get-FileHash -LiteralPath $self -Algorithm SHA256).Hash
    $expected = [string](Get-RegValue 'ScriptHash')
    if (-not $expected) { $expected = $selfHash; Set-RegValue 'ScriptHash' $selfHash }
    if ($selfHash -eq $expected) {
        foreach ($dst in @($script:AppScript, $script:DataScript)) {
            if ($dst -ieq $self) { continue }
            $ok = (Test-Path -LiteralPath $dst) -and ((Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash -eq $expected)
            if (-not $ok) { Copy-Item -LiteralPath $self -Destination $dst -Force; Write-Log "restored $dst" }
        }
    } else {
        Write-Log "this copy ($self) does not match the installed version; not copying it"
    }
    if (-not (Test-Path -LiteralPath $script:AppBat)) { [IO.File]::WriteAllText($script:AppBat, $script:BatContent, [Text.Encoding]::ASCII) }
    $a = Join-Path $script:AppDir 'blocklist.txt'
    $b = Join-Path $script:DataDir 'blocklist.txt'
    if ((Test-Path -LiteralPath $a) -and -not (Test-Path -LiteralPath $b)) { Copy-Item -LiteralPath $a -Destination $b -Force }
    elseif ((Test-Path -LiteralPath $b) -and -not (Test-Path -LiteralPath $a)) { Copy-Item -LiteralPath $b -Destination $a -Force }
}

function Lock-Folder([string]$Dir) {
    [void](Invoke-Native $script:Icacls @($Dir, '/setowner', '*S-1-5-18', '/T', '/C', '/Q'))
    [void](Invoke-Native $script:Icacls @($Dir, '/inheritance:r', '/grant:r', '*S-1-5-18:(OI)(CI)F', '*S-1-5-32-544:(OI)(CI)RX', '*S-1-5-32-545:(OI)(CI)RX', '/C', '/Q'))
    [void](Invoke-Native $script:Icacls @((Join-Path $Dir '*'), '/reset', '/T', '/C', '/Q'))
}

function Lock-HostsFile {
    [void](Invoke-Native $script:Icacls @($script:HostsPath, '/setowner', '*S-1-5-18', '/C', '/Q'))
    [void](Invoke-Native $script:Icacls @($script:HostsPath, '/inheritance:r', '/grant:r', '*S-1-5-18:F', '*S-1-5-32-544:RX', '*S-1-5-32-545:RX', '*S-1-15-2-1:RX', '*S-1-15-2-2:RX', '/C', '/Q'))
}

function Lock-RegKey {
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
    $rights = [System.Security.AccessControl.RegistryRights]'ChangePermissions, TakeOwnership, ReadKey'
    $k = $base.OpenSubKey($script:RegSub, [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree, $rights)
    if (-not $k) { return }
    $sec = New-Object System.Security.AccessControl.RegistrySecurity
    $sec.SetAccessRuleProtection($true, $false)
    foreach ($pair in @(@('S-1-5-18', 'FullControl'), @('S-1-5-32-544', 'ReadKey'), @('S-1-5-32-545', 'ReadKey'))) {
        $sid = New-Object System.Security.Principal.SecurityIdentifier($pair[0])
        $rule = New-Object System.Security.AccessControl.RegistryAccessRule($sid,
            [System.Security.AccessControl.RegistryRights]$pair[1],
            [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit',
            [System.Security.AccessControl.PropagationFlags]::None,
            [System.Security.AccessControl.AccessControlType]::Allow)
        $sec.AddAccessRule($rule)
    }
    $sec.SetOwner((New-Object System.Security.Principal.SecurityIdentifier('S-1-5-18')))
    $k.SetAccessControl($sec)
    $k.Close()
}

# Locked = owned by SYSTEM and not inheriting permissions. A folder the guard had to
# re-create is owned by SYSTEM but still inherits normal (editable) permissions.
function Test-LockedDown([string]$Path) {
    try {
        $acl = Get-Acl -LiteralPath $Path
        return (($acl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value -eq 'S-1-5-18') -and $acl.AreAccessRulesProtected)
    }
    catch { return $true }
}

# SYSTEM only: lock files, hosts and settings so an admin can't simply edit or delete them.
# Runs hourly, or right away if someone took ownership of anything or a folder was re-created.
function Invoke-Lockdown {
    if (-not (Test-IsSystem)) { return }
    $tampered = -not ((Test-LockedDown $script:AppDir) -and (Test-LockedDown $script:DataDir) -and (Test-LockedDown $script:HostsPath))
    $last = ConvertTo-Utc (Get-RegValue 'LockdownUtc')
    if (-not $tampered -and $last -and ((Get-UtcNow) - $last).TotalMinutes -lt 60) { return }
    if ($tampered -and $last) { Write-Log 'FocusGuard files or the hosts file were not locked (ownership changed or folder re-created) - locking them again' }
    Lock-Folder $script:AppDir
    Lock-Folder $script:DataDir
    # The panel (an administrator) drops its requests in the inbox, so only administrators may write there.
    [void](Invoke-Native $script:Icacls @($script:InboxDir, '/grant', '*S-1-5-32-544:(OI)(CI)M', '/C', '/Q'))
    # Signed-in users may write only their heartbeat, in its own folder.
    [void](Invoke-Native $script:Icacls @($script:BeatDir, '/grant', '*S-1-5-11:(OI)(CI)M', '/C', '/Q'))
    # Update packages: users may drop one here; the signature decides (see Install-VerifiedUpdate).
    [void](Invoke-Native $script:Icacls @($script:UpdateDir, '/grant', '*S-1-5-11:(OI)(CI)M', '/C', '/Q'))
    Lock-HostsFile
    Invoke-Step 'registry lock' { Lock-RegKey }
    Set-RegValue 'LockdownUtc' (Format-Utc (Get-UtcNow))
}

# ---------------------------------------------------------------- scheduled blocking
# A schedule window is "HH:MM-HH:MM" in PC local time, e.g. 17:00-19:00. A window may cross
# midnight (22:00-02:00). During a window the schedule's sites are blocked in the hosts file.
# Windows and sites can only be added, never removed, until the lock ends.
$script:MaxSchedules = 10
$script:DefaultScheduleSites = @('youtube.com', 'youtu.be', 'youtube-nocookie.com')

function ConvertTo-ScheduleWindow([string]$Text) {
    if (-not $Text) { return $null }
    $t = ($Text.Trim() -replace '\s', '')
    if ($t -cnotmatch '^([01]\d|2[0-3]):([0-5]\d)-([01]\d|2[0-3]):([0-5]\d)$') { return $null }
    $start = [int]$Matches[1] * 60 + [int]$Matches[2]
    $end = [int]$Matches[3] * 60 + [int]$Matches[4]
    if ($start -eq $end) { return $null }
    return $t
}

# Start and end of a window, in minutes after midnight.
function Get-ScheduleMinutes([string]$Window) {
    $w = ConvertTo-ScheduleWindow $Window
    if (-not $w) { return $null }
    $p = $w.Split('-')
    $a = $p[0].Split(':')
    $b = $p[1].Split(':')
    return [pscustomobject]@{ Start = ([int]$a[0] * 60 + [int]$a[1]); End = ([int]$b[0] * 60 + [int]$b[1]) }
}

# The sites to block right now: the schedule's sites if any window contains this local time.
function Get-ActiveScheduleSites($State, [DateTime]$LocalNow) {
    $windows = @($State.Schedules | Where-Object { $_ })
    if ($windows.Count -eq 0) { return ,@() }
    $sites = @($State.ScheduleSites | Where-Object { $_ })
    if ($sites.Count -eq 0) { $sites = @($script:DefaultScheduleSites) }
    $now = $LocalNow.Hour * 60 + $LocalNow.Minute
    foreach ($w in $windows) {
        $m = Get-ScheduleMinutes $w
        if (-not $m) { continue }
        $inside = $false
        if ($m.Start -lt $m.End) { $inside = ($now -ge $m.Start -and $now -lt $m.End) }
        else { $inside = ($now -ge $m.Start -or $now -lt $m.End) }
        if ($inside) { return ,[string[]]$sites }
    }
    return ,@()
}

function Get-LocalNow { [DateTime]::Now }

# The state used for the hosts block: the lock's own sites, plus the scheduled sites that are on now.
function Get-HostsState($State) {
    $active = Get-ActiveScheduleSites $State (Get-LocalNow)
    $extra = @(@($State.ExtraSites | Where-Object { $_ }) + @($active | Where-Object { $_ }))
    return [pscustomobject]@{ ExtraSites = [string[]]$extra }
}

# Windows typed in one box, separated by spaces or commas, e.g. "17:00-19:00, 21:00-22:00".
function Get-SchedulesFromText([string]$Text) {
    $valid = New-Object 'System.Collections.Generic.List[string]'
    $invalid = New-Object 'System.Collections.Generic.List[string]'
    foreach ($tok in @(([string]$Text) -split '[\s,;]+' | Where-Object { $_ })) {
        $n = ConvertTo-ScheduleWindow $tok
        if ($n) { if (-not $valid.Contains($n)) { $valid.Add($n) } }
        else { $invalid.Add($tok) }
    }
    return [pscustomobject]@{ Valid = [string[]]$valid.ToArray(); Invalid = [string[]]$invalid.ToArray() }
}

# For the report: "17:00-19:00 (youtube.com, ...)", plus "blocking now" if a window is open.
function Format-Schedule($State, [DateTime]$LocalNow) {
    $w = @($State.Schedules | Where-Object { $_ })
    if ($w.Count -eq 0) { return 'none' }
    $s = @($State.ScheduleSites | Where-Object { $_ })
    if ($s.Count -eq 0) { $s = @($script:DefaultScheduleSites) }
    $text = (($w -join ', ') + ' (' + ($s -join ', ') + ')')
    $active = Get-ActiveScheduleSites $State $LocalNow
    if (@($active | Where-Object { $_ }).Count -gt 0) { $text += ' - blocking NOW' }
    return $text
}

# ---------------------------------------------------------------- block list + hosts file
function ConvertFrom-HostsText([string]$Raw) {
    $set = New-Object 'System.Collections.Generic.HashSet[string]'
    $list = New-Object 'System.Collections.Generic.List[string]'
    foreach ($m in [regex]::Matches($Raw, '(?m)^[ \t]*0\.0\.0\.0[ \t]+([^\s#]+)')) {
        $d = $m.Groups[1].Value.ToLowerInvariant().TrimEnd('.')
        if ($d -eq '0.0.0.0' -or -not (Test-Domain $d)) { continue }
        if ($set.Add($d)) { $list.Add($d) }
    }
    return ,($list.ToArray())
}

function Update-Blocklist {
    $last = ConvertTo-Utc (Get-RegValue 'ListCheckedUtc')
    if ($last -and ((Get-UtcNow) - $last).TotalHours -lt 24) { return }
    # if the download fails, this makes it retry in about an hour
    Set-RegValue 'ListCheckedUtc' (Format-Utc ((Get-UtcNow).AddHours(-23)))
    Enable-Tls12
    $wc = New-Object System.Net.WebClient
    $wc.Encoding = [Text.Encoding]::UTF8
    $raw = $wc.DownloadString($script:ListUrl)
    $domains = ConvertFrom-HostsText $raw
    if ($domains.Count -lt 20000) { throw "downloaded list looked too small ($($domains.Count) entries); keeping the old one" }
    $text = ($domains -join "`r`n") + "`r`n"
    foreach ($p in @((Join-Path $script:DataDir 'blocklist.txt'), (Join-Path $script:AppDir 'blocklist.txt'))) {
        [IO.File]::WriteAllText($p, $text, [Text.Encoding]::ASCII)
    }
    Set-RegValue 'ListCheckedUtc' (Format-Utc (Get-UtcNow))
    Write-Log "block list updated: $($domains.Count) domains"
}

function Get-BlocklistPath {
    $candidates = @((Join-Path $script:DataDir 'blocklist.txt'), (Join-Path $script:AppDir 'blocklist.txt'))
    if ($PSScriptRoot) { $candidates += (Join-Path $PSScriptRoot 'blocklist.txt') }
    foreach ($p in $candidates) { if (Test-Path -LiteralPath $p) { return $p } }
    return $null
}

function Get-ExtraHostnames($State) {
    $out = New-Object 'System.Collections.Generic.List[string]'
    foreach ($s in @($State.ExtraSites | Where-Object { $_ })) {
        foreach ($prefix in @('', 'www.', 'm.', 'mobile.')) { $out.Add($prefix + $s) }
    }
    foreach ($b in $script:BypassHosts) { $out.Add($b) }
    return ,($out.ToArray())
}

function Build-HostsSection([string[]]$Names) {
    $seen = New-Object 'System.Collections.Generic.HashSet[string]'
    $uniq = New-Object 'System.Collections.Generic.List[string]'
    foreach ($n in $Names) {
        if (-not $n) { continue }
        $d = $n.Trim().ToLowerInvariant()
        if (-not $d -or $d.StartsWith('#')) { continue }
        if ($seen.Add($d)) { $uniq.Add($d) }
    }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append($script:MarkStart).Append("`r`n")
    [void]$sb.Append(('# {0} hostnames, 9 per line. Changes here are undone within a minute.' -f $uniq.Count)).Append("`r`n")
    # Several names per line keeps the Windows DNS Client fast with a big list.
    for ($i = 0; $i -lt $uniq.Count; $i += 9) {
        $n = [Math]::Min(9, $uniq.Count - $i)
        [void]$sb.Append('0.0.0.0 ').Append([string]::Join(' ', $uniq.GetRange($i, $n).ToArray())).Append("`r`n")
    }
    [void]$sb.Append($script:MarkEnd).Append("`r`n")
    return $sb.ToString()
}

function Remove-HostsSection([string]$Text) {
    if (-not $Text) { return '' }
    $pattern = '(?s)' + [regex]::Escape($script:MarkStart) + '.*?' + [regex]::Escape($script:MarkEnd) + '[^\n]*(\r?\n)?'
    return ([regex]::Replace($Text, $pattern, "`r`n")).TrimEnd()
}

function Write-HostsFile([string]$Text) {
    for ($i = 0; $i -lt 5; $i++) {
        try {
            $fi = New-Object System.IO.FileInfo($script:HostsPath)
            if ($fi.Exists -and $fi.IsReadOnly) { $fi.IsReadOnly = $false }
            [IO.File]::WriteAllText($script:HostsPath, $Text, [Text.Encoding]::ASCII)
            return
        } catch {
            if ($i -eq 4) { throw }
            Start-Sleep -Milliseconds 500
        }
    }
}

# Building the block from ~77,000 names is slow in PowerShell, so the result is cached
# and only rebuilt when the list or the extra sites change.
function Get-HostsSection($State) {
    $listPath = Get-BlocklistPath
    $listSig = 'none'
    if ($listPath) { $fi = Get-Item -LiteralPath $listPath; $listSig = '{0}:{1}' -f $fi.Length, $fi.LastWriteTimeUtc.Ticks }
    $sig = '{0}|{1}|{2}|{3}' -f $script:Version, $listSig, (@($State.ExtraSites) -join ','), ($script:BypassHosts -join ',')
    $cachePath = Join-Path $script:DataDir 'hosts-section.txt'
    if ((Test-Path -LiteralPath $cachePath) -and ([string](Get-RegValue 'SectionSig') -eq $sig)) {
        return [IO.File]::ReadAllText($cachePath)
    }
    $names = New-Object 'System.Collections.Generic.List[string]'
    if ($listPath) { $names.AddRange([IO.File]::ReadAllLines($listPath)) }
    $extra = Get-ExtraHostnames $State
    if ($null -ne $extra) { $names.AddRange([string[]]$extra) }
    $section = Build-HostsSection $names.ToArray()
    try {
        [IO.File]::WriteAllText($cachePath, $section, [Text.Encoding]::ASCII)
        Set-RegValue 'SectionSig' $sig
    } catch { }
    return $section
}

function Ensure-Hosts($State) {
    $section = Get-HostsSection $State
    $cur = ''
    if (Test-Path -LiteralPath $script:HostsPath) { $cur = [IO.File]::ReadAllText($script:HostsPath) }
    $base = Remove-HostsSection $cur
    $new = $(if ($base) { $base + "`r`n`r`n" + $section } else { $section })
    if ($new -ceq $cur) { return $false }
    Write-HostsFile $new
    Write-Log 'hosts file block list (re)applied'
    return $true
}

function Get-HostsBlockedCount {
    try {
        $txt = [IO.File]::ReadAllText($script:HostsPath)
        $m = [regex]::Match($txt, '(?s)' + [regex]::Escape($script:MarkStart) + '(.*?)' + [regex]::Escape($script:MarkEnd))
        if (-not $m.Success) { return 0 }
        $count = 0
        foreach ($ln in ($m.Groups[1].Value -split "`r?`n")) {
            if ($ln.StartsWith('0.0.0.0 ')) { $count += ($ln.Split(' ').Count - 1) }
        }
        return $count
    } catch { return 0 }
}

# ---------------------------------------------------------------- DNS filter
function ConvertTo-NormalIp([string]$Ip) {
    try { return ([System.Net.IPAddress]::Parse($Ip)).ToString() } catch { return $Ip }
}

function Test-DnsServer([string]$Ip) {
    try {
        $r = Resolve-DnsName -Name 'www.example.com' -Type A -Server $Ip -DnsOnly -QuickTimeout -ErrorAction Stop
        return [bool]$r
    } catch { return $false }
}

function Get-WantedDns([string]$Level) {
    $primary = $(if ($Level -eq 'Strict') { $script:DnsStrict } else { $script:DnsStandard })
    if ((Test-DnsServer $primary[0]) -or (Test-DnsServer $primary[1])) { return ,$primary }
    if ((Test-DnsServer $script:DnsFallback[0]) -or (Test-DnsServer $script:DnsFallback[1])) { return ,$script:DnsFallback }
    return ,$primary
}

# IPv6 DNS that Windows refused to change, one line per case: "<adapter GUID>|<its real IPv6 DNS>".
# Kept in a file, because every guard run is a new process. A line stops mattering by itself when
# the adapter's IPv6 DNS changes (for example, after the ISP changes it), so that gets tried again.
function Get-DnsV6RefusedPath { Join-Path $script:DataDir 'dns-v6-refused.txt' }

function Test-DnsV6Refused([string]$Guid, [string]$RealV6Key) {
    try {
        $f = Get-DnsV6RefusedPath
        if (-not (Test-Path -LiteralPath $f)) { return $false }
        return (@([IO.File]::ReadAllLines($f)) -contains ($Guid + '|' + $RealV6Key))
    } catch { return $false }
}

function Add-DnsV6Refused([string]$Guid, [string]$RealV6Key) {
    if (Test-DnsV6Refused $Guid $RealV6Key) { return }
    try { [IO.File]::AppendAllText((Get-DnsV6RefusedPath), ($Guid + '|' + $RealV6Key) + "`r`n", [Text.Encoding]::ASCII) } catch { }
}

function Ensure-Dns($State) {
    $want = [string[]](Get-WantedDns $State.Level)
    $want4 = @($want | Where-Object { $_ -notlike '*:*' } | ForEach-Object { ConvertTo-NormalIp $_ })
    $want6 = @($want | Where-Object { $_ -like '*:*' } | ForEach-Object { ConvertTo-NormalIp $_ })
    $changed = $false
    foreach ($a in @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' })) {
        $cur4 = @(); $cur6 = @()
        foreach ($e in @(Get-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ErrorAction SilentlyContinue)) {
            $addrs = @($e.ServerAddresses | ForEach-Object { ConvertTo-NormalIp $_ })
            if ([int]$e.AddressFamily -eq 23) { $cur6 += $addrs } else { $cur4 += $addrs }
        }
        # Windows' fec0:0:0:ffff:: entries are placeholders, not real IPv6 DNS servers.
        $real6 = @($cur6 | Where-Object { $_ -notlike 'fec0:0:0:ffff::*' })
        $real6Key = $real6 -join ','
        $refused = Test-DnsV6Refused $a.InterfaceGuid $real6Key
        $v4Ok = (($cur4 -join ',') -eq ($want4 -join ','))
        # IPv6 is fine if there is no real IPv6 DNS, it already matches, or Windows already refused
        # to change this exact IPv6 list. Without the last test the guard re-applies DNS and flushes
        # the cache every minute on such an adapter.
        $v6Ok = ($real6.Count -eq 0) -or ($real6Key -eq ($want6 -join ',')) -or $refused
        if ($v4Ok -and $v6Ok) { continue }

        if ($refused) {
            Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ServerAddresses $want4 -ErrorAction Stop
        } else {
            try { Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ServerAddresses $want -ErrorAction Stop }
            catch {
                $err = $_.Exception.Message
                Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ServerAddresses $want4 -ErrorAction Stop
                if ($real6.Count -gt 0) {
                    Add-DnsV6Refused $a.InterfaceGuid $real6Key
                    Write-Log "IPv6 DNS could not be set on adapter '$($a.Name)'. It stays at $real6Key, so IPv6 lookups there are NOT filtered. Error: $err"
                } else {
                    Write-Log "IPv6 DNS could not be set on adapter '$($a.Name)', using IPv4 only: $err"
                }
            }
        }
        Write-Log "DNS filter applied to adapter '$($a.Name)' ($($want4 -join ', '))"
        $changed = $true
    }
    return $changed
}

function Get-DnsReport {
    $known = @($script:DnsStandard + $script:DnsStrict + $script:DnsFallback | Where-Object { $_ -notlike '*:*' })
    $good = New-Object 'System.Collections.Generic.List[string]'
    $bad = New-Object 'System.Collections.Generic.List[string]'
    foreach ($a in @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' })) {
        $v4 = @(Get-DnsClientServerAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | ForEach-Object { $_.ServerAddresses })
        if ($v4.Count -gt 0 -and $known -contains $v4[0]) { $good.Add($a.Name) } else { $bad.Add($a.Name) }
    }
    if ($good.Count -eq 0 -and $bad.Count -eq 0) { return 'no network connected' }
    if ($bad.Count -eq 0) { return 'ON (' + ($good.ToArray() -join ', ') + ')' }
    return 'being fixed on: ' + ($bad.ToArray() -join ', ')
}

# ---------------------------------------------------------------- browser policies
function Ensure-Policies {
    foreach ($p in $script:Policies) {
        $k = Open-HKLM $p.Key $true
        try {
            $cur = $k.GetValue($p.Name, $null)
            $same = ($null -ne $cur) -and ([string]$cur -eq [string]$p.Value) -and ($k.GetValueKind($p.Name).ToString() -eq $p.Kind)
            if (-not $same) {
                $k.SetValue($p.Name, $p.Value, [Microsoft.Win32.RegistryValueKind]$p.Kind)
                Write-Log "browser policy set: $($p.Key)\$($p.Name)"
            }
        } finally { $k.Close() }
    }
}

function Remove-Policies {
    foreach ($p in $script:Policies) {
        try {
            $k = Open-HKLM $p.Key $true
            $k.DeleteValue($p.Name, $false)
            $k.Close()
        } catch { }
    }
}

function Get-PolicyCount {
    $ok = 0
    foreach ($p in $script:Policies) {
        try {
            $k = Open-HKLM $p.Key $false
            if ($k) {
                if ([string]$k.GetValue($p.Name) -eq [string]$p.Value) { $ok++ }
                $k.Close()
            }
        } catch { }
    }
    return $ok
}

# ---------------------------------------------------------------- shortcut
function Get-ShortcutPath { Join-Path ([Environment]::GetFolderPath('CommonDesktopDirectory')) 'FocusGuard.lnk' }

function New-DesktopShortcut {
    try {
        $sh = New-Object -ComObject WScript.Shell
        $l = $sh.CreateShortcut((Get-ShortcutPath))
        $l.TargetPath = $script:AppBat
        $l.WorkingDirectory = $script:AppDir
        $l.IconLocation = (Join-Path $script:SysRoot 'System32\shell32.dll') + ',47'
        $l.Description = 'FocusGuard - status and lock settings'
        $l.Save()
    } catch { }
}

# Puts DNS back to automatic on the adapters that carry one of our servers.
function Reset-OurDns {
    $ours = @($script:DnsStandard + $script:DnsStrict + $script:DnsFallback | ForEach-Object { ConvertTo-NormalIp $_ })
    foreach ($a in @(Get-NetAdapter -ErrorAction SilentlyContinue)) {
        $cur = @(Get-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ErrorAction SilentlyContinue | ForEach-Object { $_.ServerAddresses } | ForEach-Object { ConvertTo-NormalIp $_ })
        if (@($cur | Where-Object { $ours -contains $_ }).Count -gt 0) {
            try { Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ResetServerAddresses -ErrorAction Stop } catch { }
        }
    }
    Clear-DnsClientCache
}

# TEST BUILD ONLY: true while the test switch is set to "off". Always false in the release build.
function Test-BlockingOff {
    return ($script:TestBuild -and (Test-Path -LiteralPath $script:TestOffFlagPath))
}

# TEST BUILD ONLY: sets or clears the test switch. Does nothing in the release build.
function Set-TestBlocking([bool]$Off) {
    if (-not $script:TestBuild) { return }
    if ($Off) { [IO.File]::WriteAllText($script:TestOffFlagPath, 'off', [Text.Encoding]::ASCII) }
    elseif (Test-Path -LiteralPath $script:TestOffFlagPath) { Remove-Item -LiteralPath $script:TestOffFlagPath -Force }
}

# TEST BUILD ONLY: takes the hosts block, DNS and browser policies back off, as long as the test switch is off.
# The files, tasks and lock settings stay in place, so the switch can be turned back on.
function Clear-Blocking {
    $cur = [IO.File]::ReadAllText($script:HostsPath)
    if ($cur -match [regex]::Escape($script:MarkStart)) {
        Write-HostsFile ((Remove-HostsSection $cur) + "`r`n")
        Write-Log 'test build: hosts block removed (test switch off)'
    }
    Reset-OurDns
    Remove-Policies
}

# ---------------------------------------------------------------- verified in-place update
# The guard replaces its own copies only for an update that is (1) signed with the developer's
# private key, checked here against the public key in this script, (2) newer than this version.
# Lock settings are not touched. Without a public key, every update is refused.
function Get-ScriptVersion([string]$Text) {
    $m = [regex]::Match($Text, '(?m)^\$script:Version\s*=\s*.([0-9.]+).')
    if (-not $m.Success) { return $null }
    try { return [version]$m.Groups[1].Value } catch { return $null }
}

function Test-UpdateSignature([byte[]]$Data, [byte[]]$Signature) {
    if (-not $script:UpdatePublicKey) { return $false }
    try {
        $rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider
        $rsa.FromXmlString($script:UpdatePublicKey)
        return [bool]$rsa.VerifyData($Data, 'SHA256', $Signature)
    } catch { return $false }
}

# Each guard run: applies an update package from the update folder, or removes it if it is not valid.
function Install-VerifiedUpdate {
    $new = Join-Path $script:UpdateDir 'FocusGuard.ps1'
    $sigPath = Join-Path $script:UpdateDir 'FocusGuard.sig'
    if (-not (Test-Path -LiteralPath $new) -and -not (Test-Path -LiteralPath $sigPath)) { return $false }
    $applied = $false
    $why = ''
    try {
        if (-not (Test-Path -LiteralPath $new) -or -not (Test-Path -LiteralPath $sigPath)) { throw 'the package is incomplete' }
        $data = [IO.File]::ReadAllBytes($new)
        $sig = [Convert]::FromBase64String(([IO.File]::ReadAllText($sigPath)).Trim())
        $ver = Get-ScriptVersion ([Text.Encoding]::ASCII.GetString($data))
        if (-not (Test-UpdateSignature $data $sig)) { $why = 'the signature is not valid' }
        elseif (-not $ver) { $why = 'the version was not found' }
        elseif ($ver -le [version]$script:Version) { $why = "version $ver is not newer than $($script:Version)" }
        else {
            # Copy first, then record the new hash: if the copy fails, the old hash still matches the old copies.
            foreach ($dst in @($script:AppScript, $script:DataScript)) { [IO.File]::WriteAllBytes($dst, $data) }
            Set-RegValue 'ScriptHash' ((Get-FileHash -LiteralPath $new -Algorithm SHA256).Hash)
            $applied = $true
            Write-Log "updated in place to version $ver (lock settings unchanged)"
        }
    } catch { $why = $_.Exception.Message }
    if (-not $applied) { Write-Log "update not applied: $why" }
    foreach ($f in @($new, $sigPath)) { try { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue } catch { } }
    return $applied
}

# ---------------------------------------------------------------- guard cycle
function Enter-Lock([int]$WaitMs) {
    try {
        $script:Mutex = New-Object System.Threading.Mutex($false, 'Global\FocusGuardEnforcer')
        return $script:Mutex.WaitOne($WaitMs)
    } catch { return $true }   # abandoned mutex = ours now; if mutexes fail, run anyway
}

function Exit-Lock {
    try { $script:Mutex.ReleaseMutex() } catch { }
    try { $script:Mutex.Dispose() } catch { }
}

# The guard tasks are deleted last: this code runs inside one of them, and if Windows
# stops a task's process when the task is deleted, everything else is already undone.
function Invoke-Uninstall {
    Write-Log 'lock period is over and removal was requested - removing FocusGuard'
    try {
        [void](Invoke-Native $script:Icacls @($script:HostsPath, '/reset', '/C', '/Q'))
        $cur = [IO.File]::ReadAllText($script:HostsPath)
        Write-HostsFile ((Remove-HostsSection $cur) + "`r`n")
    } catch { }
    try {
        Reset-OurDns
    } catch { }
    Remove-Policies
    try { Remove-Item -LiteralPath (Get-ShortcutPath) -Force -ErrorAction SilentlyContinue } catch { }
    try {
        $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
        $base.DeleteSubKeyTree($script:RegSub, $false)
    } catch { }
    try { Remove-Item -LiteralPath $script:ConfigPath -Force -ErrorAction SilentlyContinue } catch { }
    Set-Location -LiteralPath $script:SysRoot
    foreach ($dir in @($script:AppDir, $script:DataDir)) {
        if (-not (Test-Path -LiteralPath $dir)) { continue }
        [void](Invoke-Native $script:Icacls @($dir, '/setowner', '*S-1-5-32-544', '/T', '/C', '/Q'))
        [void](Invoke-Native $script:Icacls @($dir, '/reset', '/T', '/C', '/Q'))
        try { Remove-Item -LiteralPath $dir -Recurse -Force } catch { }
    }
    Stop-Helpers
    try {
        $root = (Get-TaskService).GetFolder('\')
        $helpers = @($root.GetTasks(1) | ForEach-Object { [string]$_.Name } | Where-Object { $_ -like 'FocusGuard Helper*' })
        foreach ($n in @($helpers + @($script:TaskMain, $script:TaskWatch, $script:TaskRepair))) { try { $root.DeleteTask($n, 0) } catch { } }
    } catch { }
}

# $NetTime gives internet time (a parameter so the tests can fake it).
function Invoke-EnforceCycle([scriptblock]$NetTime = { Get-NetworkUtc }) {
    $st = Read-State
    if (-not $st) { return 'not-installed' }

    # While a turn-off wait runs, check the real time every run: a wrong PC clock must not
    # end the request early, and the panel needs the right time. No internet: keep it.
    $net = $null
    if ([int]$st.DelayHours -gt 0 -and $st.PendingStartUtc) { $net = & $NetTime }
    $expired = $false
    if ($null -ne $net) { $expired = Clear-ExpiredRequest $st $net }
    $inbox = Invoke-Inbox $st $NetTime
    if ($expired) { $inbox.Messages.Insert(0, 'The turn-off request ran out.') }
    $message = $inbox.Messages.ToArray() -join ' '
    if ($inbox.Uninstall) {
        if ($null -eq $net) { $net = & $NetTime }
        if (Test-RemovalAllowed $st $net) {
            Invoke-Uninstall
            return 'uninstalled'
        }
        # Refused. The turn-off request is kept, unless internet time says it ran out.
        $message = Get-RemovalMessage $st $net
        if ($null -ne $net) { [void](Clear-ExpiredRequest $st $net) }
        Write-Log $message
    }

    Save-State $st
    $script:NeedFlush = $false
    Invoke-Step 'update'     { [void](Install-VerifiedUpdate) }
    Invoke-Step 'files'      { Ensure-Files }
    Invoke-Step 'tasks'      { Ensure-Tasks $st }
    Invoke-Step 'block list' { Update-Blocklist }
    if (Test-BlockingOff) {
        # TEST BUILD ONLY: the test switch is off, so no blocking layer is applied.
        Invoke-Step 'test off'   { Clear-Blocking }
    } else {
        Invoke-Step 'hosts file' { if (Ensure-Hosts (Get-HostsState $st)) { $script:NeedFlush = $true } }
        Invoke-Step 'DNS filter' { if (Ensure-Dns $st) { $script:NeedFlush = $true } }
        Invoke-Step 'browsers'   { Ensure-Policies }
        Invoke-Step 'apps'       { Stop-BlockedApps $st }
    }
    Invoke-Step 'helper'     { Stop-StaleHelpers $st }
    if ($script:NeedFlush) { Invoke-Step 'DNS cache' { Clear-DnsClientCache } }
    Invoke-Step 'lock-down'  { Invoke-Lockdown }
    $offset = $null
    if ($null -ne $net) { $offset = [Math]::Round(($net - (Get-UtcNow)).TotalSeconds) }
    Write-Status $st $message $offset
    Remove-RepairTask
    return 'ok'
}

# ---------------------------------------------------------------- helper (his session)
# Runs as the protected user (not elevated), started by the "FocusGuard Helper" task at
# logon and every minute when it isn't running. Closes browser tabs whose title has a
# blocked word, and closes blocked programs. Ended in Task Manager, it's back within a minute;
# suspended or stuck, the guard ends it (no heartbeat for 90 s) and it's back within 2 minutes.
$script:HelperTypes = @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class FgUser32 {
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder text, int maxCount);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowTextLength(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int cmdShow);
    [DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
    public static string Title(IntPtr hWnd) {
        int n = GetWindowTextLength(hWnd);
        if (n <= 0) return "";
        StringBuilder sb = new StringBuilder(n + 1);
        GetWindowText(hWnd, sb, sb.Capacity);
        return sb.ToString();
    }
}
'@

function Get-ConfigWriteTime {
    try { if (Test-Path -LiteralPath $script:ConfigPath) { return [IO.File]::GetLastWriteTimeUtc($script:ConfigPath) } } catch { }
    return $null
}

function Show-HelperBalloon([string]$Text) {
    $hp = $script:hp
    $now = $hp.Clock.ElapsedMilliseconds
    if ($now - $hp.BalloonAt -lt 5000) { return }   # at most one note every 5 seconds
    $hp.BalloonAt = $now
    try { $hp.Icon.ShowBalloonTip(3000, 'FocusGuard', $Text, [System.Windows.Forms.ToolTipIcon]::Info) } catch { }
}

# Every few seconds: re-read the lock if config.json changed. Quit when FocusGuard is gone.
# If the lock can't be read, keep using the last one.
function Update-HelperState {
    $hp = $script:hp
    $t = Get-ConfigWriteTime
    if ($null -eq $t) {
        if (-not (Read-State)) { $hp.Quit = $true; $hp.Ctx.ExitThread() }
        return
    }
    if ($t -eq $hp.ConfigTime) { return }
    try {
        $cfgOk = $false
        try { $cfgOk = [bool]([IO.File]::ReadAllText($script:ConfigPath) | ConvertFrom-Json) } catch { }
        $st = Read-State
        # If config.json was half-written, read it again next time (don't remember its time).
        if ($st) { $hp.State = $st; $hp.Words = Get-BlockWords $st; $hp.LastKey = ''; if ($cfgOk) { $hp.ConfigTime = $t } }
    } catch { }
}

function Invoke-HelperWordCheck([long]$Now) {
    $hp = $script:hp
    $h = [FgUser32]::GetForegroundWindow()
    if ($h -eq [IntPtr]::Zero) { return }
    $title = [FgUser32]::Title($h)
    $key = [string]$h + '|' + $title
    if ($key -eq $hp.LastKey) { return }   # same window and title as last time: already checked
    $hp.LastKey = $key
    if (-not $title) { return }
    $procId = [uint32]0
    [void][FgUser32]::GetWindowThreadProcessId($h, [ref]$procId)
    $name = ''
    try { $name = [Diagnostics.Process]::GetProcessById([int]$procId).ProcessName } catch { return }
    if (-not (Get-WordHit $name $title $hp.State $hp.Words)) { return }
    if ([FgUser32]::GetForegroundWindow() -ne $h) { return }   # he switched windows: don't close the wrong one
    [System.Windows.Forms.SendKeys]::SendWait('^w')            # close the tab
    $hp.Pending = @{ Hwnd = $h; Title = $title; At = $Now }
    $hp.LastKey = ''
    Show-HelperBalloon 'FocusGuard closed a page.'
}

function Invoke-HelperAppCheck {
    $hp = $script:hp
    $st = $hp.State
    $apps = @($st.BlockedApps)
    $tor = ($st.Level -eq 'Strict')
    if ($apps.Count -eq 0 -and -not $tor) { return }
    foreach ($p in [Diagnostics.Process]::GetProcesses()) {
        try {
            if ($p.SessionId -ne $hp.Session) { continue }
            $n = $p.ProcessName.ToLowerInvariant() + '.exe'
            if (($apps -notcontains $n) -and -not ($tor -and $n -eq 'firefox.exe')) { continue }
            $path = $null
            try { $path = $p.MainModule.FileName } catch { }
            if (Test-AppBlocked $n $path $hp.Me $st) {
                $p.Kill()
                Show-HelperBalloon ('FocusGuard blocked ' + $p.ProcessName + '.')
            }
        } catch { } finally { $p.Dispose() }
    }
}

# Every 500 ms: the word check (plus the close-window fallback); every second: the app check.
# The helper can't write log.txt (no rights), so it keeps its own small log in his profile.
function Write-HelperLog([string]$Message) {
    try {
        $dir = Join-Path $env:LOCALAPPDATA 'FocusGuard'
        if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
        $f = Join-Path $dir 'helper-log.txt'
        if ((Test-Path -LiteralPath $f) -and (Get-Item -LiteralPath $f).Length -gt 100000) { Remove-Item -LiteralPath $f -Force }
        [IO.File]::AppendAllText($f, ('{0}  {1}' -f (Format-Utc (Get-UtcNow)), $Message) + "`r`n", [Text.Encoding]::ASCII)
    } catch { }
}

function Write-HelperBeat {
    try { [IO.File]::WriteAllText((Get-HelperBeatPath $script:hp.Me), (Format-Utc (Get-UtcNow)), [Text.Encoding]::ASCII) } catch { }
}

function Invoke-HelperTick {
    $hp = $script:hp
    $hp.Tick = $hp.Tick + 1
    if ($hp.Tick % 10 -eq 0) { Write-HelperBeat; Update-HelperState }
    if ($hp.Quit) { return }
    $now = $hp.Clock.ElapsedMilliseconds
    if ($hp.Pending) {
        if ($now - $hp.Pending.At -ge 1000) {
            # After a second, Ctrl+W didn't close it (same window, same title): close the whole window.
            # (A second, not less, so a slow browser isn't closed with all its tabs.)
            $h = [FgUser32]::GetForegroundWindow()
            if ($h -eq $hp.Pending.Hwnd -and [FgUser32]::Title($h) -eq $hp.Pending.Title) {
                [void][FgUser32]::PostMessage($h, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)   # WM_CLOSE
            }
            $hp.Pending = $null
            $hp.CooldownUntil = $now + 1000
        }
    } elseif ($now -ge $hp.CooldownUntil) {
        Invoke-HelperWordCheck $now
    }
    if ($hp.Tick % 2 -eq 0) { Invoke-HelperAppCheck }
}

function Start-Helper {
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $st = Read-State
    if (-not $st -or (@($st.ProtectedUsers) -notcontains $me)) { return }   # not installed, or not his account
    $mutex = New-Object Threading.Mutex($false, 'Local\FocusGuardHelper')
    $owned = $false
    try { $owned = $mutex.WaitOne(0) } catch { $owned = $true }   # abandoned by an ended helper: ours now
    # Already running in this session - unless no helper has answered for a while (then the
    # lock is held by something else, e.g. a stuck helper or a program that grabbed the name).
    if (-not $owned -and -not (Test-HelperStale (Get-HelperBeat $me) ([DateTime]::MinValue) (Get-UtcNow))) { return }

    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    if (-not ('FgUser32' -as [type])) { Add-Type -TypeDefinition $script:HelperTypes }
    try { [void][FgUser32]::ShowWindow([FgUser32]::GetConsoleWindow(), 0) } catch { }   # no console window

    $icon = New-Object System.Windows.Forms.NotifyIcon
    $icon.Icon = [System.Drawing.SystemIcons]::Shield
    $icon.Text = 'FocusGuard is on'
    $icon.Visible = $true
    $ctx = New-Object System.Windows.Forms.ApplicationContext
    $script:hp = @{
        State = $st; Words = (Get-BlockWords $st); Me = $me; Icon = $icon; Ctx = $ctx
        Session = [Diagnostics.Process]::GetCurrentProcess().SessionId
        Clock = [Diagnostics.Stopwatch]::StartNew(); Tick = 0; Pending = $null; CooldownUntil = 0
        LastKey = ''; BalloonAt = -100000; Quit = $false; ConfigTime = (Get-ConfigWriteTime)
    }
    Write-HelperBeat
    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 500
    $timer.Add_Tick({ try { Invoke-HelperTick } catch { if ($script:hp.Tick % 120 -eq 0) { Write-HelperLog ('tick: ' + $_.Exception.Message) } } })
    $timer.Start()
    try { [System.Windows.Forms.Application]::Run($ctx) }
    finally {
        $timer.Stop(); $timer.Dispose()
        $icon.Visible = $false; $icon.Dispose()
        if ($owned) { try { $mutex.ReleaseMutex() } catch { } }
    }
}

# ---------------------------------------------------------------- control panel
# Delay mode: $UnlockUtc = a date long past (2020-01-01) and $DelayHours > 0. $UserSid: the account apps and words are blocked for.
function Install-FocusGuard([DateTime]$UnlockUtc, [string]$Level, [string[]]$Sites, [int]$DelayHours = 0,
                            [string[]]$Apps = @(), [string[]]$Words = @(), [string]$UserSid = '',
                            [string[]]$Schedules = @(), [string[]]$ScheduleSites = @()) {
    if ($DelayHours -lt 0) { $DelayHours = 0 }
    if ($DelayHours -gt $script:MaxDelayHours) { $DelayHours = $script:MaxDelayHours }
    foreach ($d in @($script:AppDir, $script:DataDir, $script:InboxDir, $script:BeatDir, $script:UpdateDir)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    foreach ($dst in @($script:AppScript, $script:DataScript)) {
        if ($dst -ine $PSCommandPath) { Copy-Item -LiteralPath $PSCommandPath -Destination $dst -Force }
    }
    [IO.File]::WriteAllText($script:AppBat, $script:BatContent, [Text.Encoding]::ASCII)
    $srcList = Join-Path (Split-Path -Parent $PSCommandPath) 'blocklist.txt'
    if (Test-Path -LiteralPath $srcList) {
        foreach ($dir in @($script:AppDir, $script:DataDir)) {
            $dst = Join-Path $dir 'blocklist.txt'
            if ($dst -ine $srcList) { Copy-Item -LiteralPath $srcList -Destination $dst -Force }
        }
    }
    Get-ChildItem -LiteralPath $script:AppDir, $script:DataDir -File -ErrorAction SilentlyContinue | Unblock-File -ErrorAction SilentlyContinue
    Set-RegValue 'ScriptHash' (Get-FileHash -LiteralPath $PSCommandPath -Algorithm SHA256).Hash
    Save-State ([pscustomobject]@{ UnlockUtc = $UnlockUtc; Level = $Level; ExtraSites = [string[]]@($Sites); InstalledUtc = (Get-UtcNow)
                                   DelayHours = $DelayHours; PendingStartUtc = $null
                                   BlockedApps = [string[]]@($Apps | Where-Object { $_ }); BlockedWords = [string[]]@($Words | Where-Object { $_ })
                                   ProtectedUsers = [string[]]@($UserSid | Where-Object { $_ })
                                   Schedules = [string[]]@($Schedules | Where-Object { $_ }); ScheduleSites = [string[]]@($ScheduleSites | Where-Object { $_ }) })
    New-DesktopShortcut
    $how = $(if ($DelayHours -gt 0) { "time delay of $DelayHours hours" } else { "locked until $(Format-Utc $UnlockUtc)" })
    Write-Log "installed: $how, level $Level, $(@($Apps).Count) apps, $(@($Words).Count) own words"

    $script:StepErrors.Clear()
    if (-not (Enter-Lock 30000)) { throw 'Another FocusGuard run is busy. Try again in a minute.' }
    try { [void](Invoke-EnforceCycle) } finally { Exit-Lock }
    [void](Start-Enforcer)   # first SYSTEM run locks the files down
    # Start the helper now instead of within a minute.
    try { [void](Get-TaskService).GetFolder('\').GetTask((Get-HelperTaskName 0)).Run($null) } catch { }
}

function Send-Request([hashtable]$Request) {
    $name = 'request-{0}.json' -f [DateTime]::UtcNow.Ticks
    [IO.File]::WriteAllText((Join-Path $script:InboxDir $name), ($Request | ConvertTo-Json), [Text.Encoding]::ASCII)
}

function Wait-Applied([DateTime]$Since, [int]$Seconds) {
    $deadline = (Get-UtcNow).AddSeconds($Seconds)
    while ((Get-UtcNow) -lt $deadline) {
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 400
        $pending = @(Get-ChildItem -LiteralPath $script:InboxDir -Filter 'request-*.json' -ErrorAction SilentlyContinue).Count
        $s = Read-Status
        if ($pending -eq 0 -and $s) {
            $lr = ConvertTo-Utc $s.LastRunUtc
            if ($lr -and $lr -ge $Since.AddSeconds(-1)) { return $true }
        }
    }
    return $false
}

function Wait-Removal([DateTime]$Since, [int]$Seconds) {
    $deadline = (Get-UtcNow).AddSeconds($Seconds)
    while ((Get-UtcNow) -lt $deadline) {
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 500
        if (-not (Read-State)) { return 'removed' }
        $s = Read-Status
        if ($s -and $s.MessageUtc) {
            $mu = ConvertTo-Utc $s.MessageUtc
            if ($mu -and $mu -ge $Since.AddSeconds(-1)) { return [string]$s.Message }
        }
    }
    return $null
}

function Show-Msg([string]$Text, [string]$Icon = 'Information', [string]$Buttons = 'OK') {
    $b = [System.Windows.Forms.MessageBoxButtons]$Buttons
    $i = [System.Windows.Forms.MessageBoxIcon]$Icon
    if ($script:ui -and $script:ui.Form) { return [string][System.Windows.Forms.MessageBox]::Show($script:ui.Form, $Text, 'FocusGuard', $b, $i) }
    return [string][System.Windows.Forms.MessageBox]::Show($Text, 'FocusGuard', $b, $i)
}

function New-Ctl([string]$Type, $Parent, [int]$X, [int]$Y, [int]$W, [int]$H, [string]$Text = '') {
    $c = New-Object ('System.Windows.Forms.' + $Type)
    $c.Location = New-Object System.Drawing.Point($X, $Y)
    $c.Size = New-Object System.Drawing.Size($W, $H)
    if ($Text) { $c.Text = $Text }
    $Parent.Controls.Add($c)
    return $c
}

function Set-Busy([bool]$On, [string]$Text = '') {
    $ui = $script:ui
    $script:Busy = $On
    foreach ($c in @($ui.Apply, $ui.Uninstall, $ui.Refresh, $ui.Close, $ui.AddApp)) { $c.Enabled = -not $On }
    if ($On) {
        $ui.Status.Text = $Text
        $ui.Status.ForeColor = [System.Drawing.Color]::FromArgb(60, 60, 60)
        $ui.Form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
    } else {
        $ui.Form.Cursor = [System.Windows.Forms.Cursors]::Default
    }
    $ui.Form.Refresh()
    [System.Windows.Forms.Application]::DoEvents()
}

# "24 hours", "48 hours", "72 hours", "7 days"
function Format-DelayChoice([int]$Hours) {
    if ($Hours -ge 96 -and $Hours % 24 -eq 0) { return ('{0} days' -f ($Hours / 24)) }
    return ('{0} hours' -f $Hours)
}

# Which delay choice to show: the current one, or the next longer one. Default 48 hours.
function Get-DelayChoiceIndex([int]$Hours) {
    if ($Hours -le 0) { $Hours = 48 }
    for ($i = 0; $i -lt $script:DelayChoices.Count; $i++) { if ($script:DelayChoices[$i] -ge $Hours) { return $i } }
    return ($script:DelayChoices.Count - 1)
}

# First status line for a time-delay lock.
function Format-DelayText($State, [DateTime]$NowUtc) {
    $ds = Get-DelayStatus $State $NowUtc
    if ($ds -eq 'Waiting' -or $ds -eq 'Ready') {
        $ready = ([DateTime]$State.PendingStartUtc).AddHours([int]$State.DelayHours)
        if ($ds -eq 'Waiting') { return ('Turn-off requested. ' + (Format-HoursLeft ($ready - $NowUtc)) + ' left.') }
        return ('Ready to turn off. You have ' + (Format-HoursLeft ($ready.AddHours($script:ConfirmHours) - $NowUtc)) + ' to confirm.')
    }
    return ('ON - turning it off takes ' + (Format-DelayChoice ([int]$State.DelayHours)) + '.')
}

# The account signed in to this desktop: the owner of explorer.exe in this session. The panel
# runs elevated, maybe with another admin account's password, and that isn't who to protect.
function Get-SessionUserSid {
    try {
        $session = [Diagnostics.Process]::GetCurrentProcess().SessionId
        foreach ($p in @(Get-CimInstance -ClassName Win32_Process -Filter "Name='explorer.exe'" -ErrorAction Stop)) {
            if ([int]$p.SessionId -ne $session) { continue }
            $sid = [string](Invoke-CimMethod -InputObject $p -MethodName GetOwnerSid -ErrorAction Stop).Sid
            if ($sid) { return $sid }
        }
    } catch { }
    return [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
}

function Get-AccountName([string]$Sid) {
    try { return (New-Object Security.Principal.SecurityIdentifier($Sid)).Translate([Security.Principal.NTAccount]).Value }
    catch { return $Sid }
}

function Get-ProtectionReport($State) {
    $fmt = '{0,-15}{1}'
    $rows = New-Object 'System.Collections.Generic.List[string]'
    $type = 'until a date'
    if ([int]$State.DelayHours -gt 0) { $type = 'time delay - turning it off takes ' + (Format-DelayChoice ([int]$State.DelayHours)) }
    $rows.Add(($fmt -f 'Lock type', $type))
    $rows.Add(($fmt -f 'Level', $(if ($State.Level -eq 'Strict') { 'Strict (CleanBrowsing Family filter)' } else { 'Standard (CleanBrowsing Adult filter)' })))
    $n = Get-HostsBlockedCount
    $rows.Add(($fmt -f 'Site list', $(if ($n -gt 0) { '{0:N0} hostnames blocked in the hosts file' -f $n } else { 'not applied yet' })))
    $dns = 'unknown'
    try { $dns = Get-DnsReport } catch { }
    $rows.Add(($fmt -f 'DNS filter', $dns))
    $pc = Get-PolicyCount
    $rows.Add(($fmt -f 'Browsers', $(if ($pc -eq $script:Policies.Count) { 'secure-DNS bypass off, SafeSearch forced' } else { "$pc of $($script:Policies.Count) settings in place" })))
    $na = @($State.BlockedApps).Count
    $rows.Add(($fmt -f 'Blocked apps', $(if ($na -gt 0) { "$na (only for your account)" } else { 'none' })))
    $nw = @($State.BlockedWords).Count
    $rows.Add(($fmt -f 'Blocked words', $(if ($nw -gt 0) { "built-in + $nw of yours" } else { 'built-in list' })))
    $rows.Add(($fmt -f 'Schedule', (Format-Schedule $State (Get-LocalNow))))
    $tOk = 0
    try {
        $root = (Get-TaskService).GetFolder('\')
        foreach ($t in @($script:TaskMain, $script:TaskWatch)) { try { if ($root.GetTask($t).Enabled) { $tOk++ } } catch { } }
    } catch { }
    $script:GuardTasksOk = $tOk
    $rows.Add(($fmt -f 'Guard', "$tOk of 2 guard tasks active"))
    if (@($State.ProtectedUsers).Count -gt 0) {
        $beat = $null
        foreach ($sid in @($State.ProtectedUsers)) { $b = Get-HelperBeat $sid; if ($b -and (-not $beat -or $b -gt $beat)) { $beat = $b } }
        $rows.Add(($fmt -f 'Helper', (Format-HelperState $beat (Get-UtcNow))))
    }
    $s = Read-Status
    $lr = $null
    if ($s) { $lr = ConvertTo-Utc $s.LastRunUtc }
    $rows.Add(($fmt -f 'Last check', $(if ($lr) { Format-Ago ((Get-UtcNow) - $lr) } else { 'waiting for first run' })))
    if ($s -and $s.Message) {
        $mu = ConvertTo-Utc $s.MessageUtc
        # First row, so it's seen without scrolling.
        if ($mu -and ((Get-UtcNow) - $mu).TotalMinutes -lt 30) { $rows.Insert(0, ($fmt -f 'Note', [string]$s.Message)) }
    }
    return ($rows.ToArray() -join "`r`n")
}

# PC time corrected by the guard's last internet-time check (the PC clock can be wrong).
function Get-PanelNow {
    $now = Get-UtcNow
    $s = Read-Status
    if ($s -and $null -ne $s.ClockOffsetSec) { try { return $now.AddSeconds([double]$s.ClockOffsetSec) } catch { } }
    return $now
}

function Update-UntilLabel {
    $ui = $script:ui
    $st = $script:PanelState
    $ui.DelayNote.Text = ''
    if ($ui.Delay.Enabled) { $ui.DelayNote.Text = $(if ($st) { 'can only be made longer' } else { 'then 24 hours to confirm' }) }
    if (-not $ui.Days.Enabled) { $ui.Until.Text = ''; return }
    $days = [int]$ui.Days.Value
    $now = Get-UtcNow
    if ($st) {
        if ($days -le 0) { $ui.Until.Text = '(end date stays the same)'; return }
        $base = $st.UnlockUtc
        if ($base -lt $now) { $base = $now }
        $ui.Until.Text = '-> new end: ' + (Format-Local $base.AddDays($days))
    } else {
        $ui.Until.Text = '-> until ' + (Format-Local $now.AddDays($days))
    }
}

# Turns on the inputs that fit the chosen lock type (before starting) or the running lock.
function Update-LockTypeControls {
    $ui = $script:ui
    $st = $script:PanelState
    if ($st) {
        $delayMode = ([int]$st.DelayHours -gt 0)
        $ui.ByDate.Enabled = $false
        $ui.ByDelay.Enabled = $false
        $ui.Days.Enabled = -not $delayMode
        $ui.Delay.Enabled = $delayMode
    } else {
        $ui.ByDate.Enabled = $true
        $ui.ByDelay.Enabled = $true
        $ui.Days.Enabled = $ui.ByDate.Checked
        $ui.Delay.Enabled = $ui.ByDelay.Checked
    }
    Update-UntilLabel
}

function Update-Panel([switch]$Quiet) {
    if ($script:Busy) { return }
    $ui = $script:ui
    $st = Read-State
    $script:PanelState = $st
    $installed = [bool]$st
    $modeChanged = ($script:PanelInstalled -ne $installed)
    $script:PanelInstalled = $installed
    $green = [System.Drawing.Color]::FromArgb(0, 120, 60)
    $orange = [System.Drawing.Color]::FromArgb(180, 100, 0)

    if (-not $installed) {
        $ui.Status.Text = "Not active yet.`r`nChoose how to lock, then press Start lock."
        $ui.Status.ForeColor = [System.Drawing.Color]::FromArgb(90, 90, 90)
        $ui.Report.Text = "Nothing is blocked yet.`r`n`r`nUntil a date: FocusGuard can't be removed before that date.`r`nTime delay: to turn it off, you ask, then you wait (for example 48 hours).`r`n`r`nThere is no override code - not even for you."
        if ($modeChanged) {
            $ui.ByDate.Checked = $true
            $ui.Days.Minimum = 1
            $ui.Days.Value = 30
            $ui.Delay.SelectedIndex = Get-DelayChoiceIndex 48
            $ui.Std.Enabled = $true
            $ui.Std.Checked = $true
            $ui.SitesLbl.Text = 'Extra sites to block, one per line (optional), e.g. reddit.com'
            $ui.AppsLbl.Text = 'Programs to block, one per line (optional), e.g. Telegram'
            $ui.WordsLbl.Text = 'Your own words, one per line (optional). The built-in list is always on.'
            $ui.TabSites.Text = 'Sites'
            $ui.TabApps.Text = 'Apps'
            $ui.TabWords.Text = 'Words'
            $ui.TabSched.Text = 'Schedule'
            $ui.Apply.Text = 'Start lock'
        }
        $ui.Uninstall.Text = 'Uninstall'
        $ui.Uninstall.Enabled = $false
    } else {
        $now = Get-PanelNow
        if ([int]$st.DelayHours -gt 0) {
            $ds = Get-DelayStatus $st $now
            $hint = 'To turn it off, press Turn off... and wait.'
            $ui.Uninstall.Text = 'Turn off...'
            $ui.Status.ForeColor = $green
            if ($ds -eq 'Waiting') { $hint = 'You can still cancel it.'; $ui.Uninstall.Text = 'Cancel request'; $ui.Status.ForeColor = $orange }
            if ($ds -eq 'Ready') { $hint = 'Press Turn off now. If you do nothing, it stays on.'; $ui.Uninstall.Text = 'Turn off now'; $ui.Status.ForeColor = $orange }
            $ui.Status.Text = (Format-DelayText $st $now) + "`r`n" + $hint
        } else {
            $left = $st.UnlockUtc - $now
            if ($left.TotalSeconds -gt 0) {
                $ui.Status.Text = "LOCKED - $(Format-Remaining $left) left`r`nUntil $(Format-Local $st.UnlockUtc)"
                $ui.Status.ForeColor = $green
            } else {
                $ui.Status.Text = "The lock period is over.`r`nYou can uninstall now, or add days to lock again."
                $ui.Status.ForeColor = $orange
            }
            $ui.Uninstall.Text = 'Uninstall'
        }
        $ui.Report.Text = Get-ProtectionReport $st
        if ($modeChanged) {
            if ([int]$st.DelayHours -gt 0) { $ui.ByDelay.Checked = $true } else { $ui.ByDate.Checked = $true }
            $ui.Days.Minimum = 0
            $ui.Days.Value = 0
            $ui.Delay.SelectedIndex = Get-DelayChoiceIndex ([int]$st.DelayHours)
            $ui.SitesLbl.Text = 'Add more sites to block, one per line'
            $ui.AppsLbl.Text = 'Add more programs to block, one per line'
            $ui.WordsLbl.Text = 'Add more words, one per line. The built-in list is always on.'
            $ui.Apply.Text = 'Apply changes'
            if ($st.Level -eq 'Strict') { $ui.Strict.Checked = $true } else { $ui.Std.Checked = $true }
        }
        $ui.TabSites.Text = 'Sites (' + @($st.ExtraSites).Count + ')'
        $ui.TabApps.Text = 'Apps (' + @($st.BlockedApps).Count + ')'
        $ui.TabWords.Text = 'Words (' + @($st.BlockedWords).Count + ')'
        $ui.TabSched.Text = 'Schedule (' + @($st.Schedules).Count + ')'
        if ($st.Level -eq 'Strict') { $ui.Strict.Checked = $true; $ui.Std.Enabled = $false } else { $ui.Std.Enabled = $true }
        $ui.Uninstall.Enabled = $true
        if ($script:TestBuild -and $ui.TestToggle) { $ui.TestToggle.Text = $(if (Test-BlockingOff) { 'TEST: blocking OFF - turn on' } else { 'TEST: blocking ON - turn off' }) }
        # Guard tasks missing (deleted?) - put them back right away.
        if (-not $Quiet -and $script:GuardTasksOk -lt 2) { try { [void](Start-Enforcer) } catch { } }
    }
    Update-LockTypeControls
}

function Invoke-StartLock([string]$Level, [string[]]$Sites, [string[]]$Apps, [string[]]$Words,
                         [string[]]$Schedules = @(), [string[]]$ScheduleSites = @()) {
    $ui = $script:ui
    $delay = 0
    $unlock = Get-UtcNow
    if ($ui.ByDelay.Checked) {
        # Removal needs internet time >= UnlockUtc: use a date that has surely passed, not the PC clock.
        $unlock = New-Object DateTime(2020, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)
        $delay = $script:DelayChoices[[Math]::Max(0, $ui.Delay.SelectedIndex)]
        $what = "FocusGuard will block adult websites, with no end date.`r`n`r`nTo turn it off later, you must ask, then wait $(Format-DelayChoice $delay). After that you have 24 hours to confirm. You can cancel while you wait."
    } else {
        $days = [int]$ui.Days.Value
        if ($days -lt 1) { return }
        $unlock = (Get-UtcNow).AddDays($days)
        $what = "FocusGuard will block adult websites until:`r`n`r`n      $(Format-Local $unlock)`r`n`r`nUntil then you will NOT be able to uninstall it, pause it or shorten the lock."
    }
    $sid = Get-SessionUserSid
    $lines = New-Object 'System.Collections.Generic.List[string]'
    $lines.Add($what)
    $lines.Add('')
    $lines.Add("Level: $Level")
    if (@($Apps).Count -gt 0) { $lines.Add('Blocked apps: ' + (@($Apps) -join ', ')) }
    if (@($Words).Count -gt 0) { $lines.Add('Your blocked words: ' + (@($Words) -join ', ')) }
    if (@($Schedules).Count -gt 0) { $lines.Add('Scheduled blocking: ' + (@($Schedules) -join ', ') + ' (' + ((@($ScheduleSites) + @($script:DefaultScheduleSites) | Where-Object { $_ } | Select-Object -First 3) -join ', ') + ')') }
    $lines.Add('Apps and words will be blocked for: ' + (Get-AccountName $sid))
    if ((@($Apps).Count + @($Words).Count) -gt 0) { $lines.Add("You can't unblock these until the lock ends.") }
    $lines.Add('')
    $lines.Add('There is no override code. Start now?')
    if ((Show-Msg ($lines.ToArray() -join "`r`n") 'Warning' 'YesNo') -ne 'Yes') { return }
    Set-Busy $true 'Setting up... downloading the latest block list (can take a minute).'
    $err = $null
    try { Install-FocusGuard -UnlockUtc $unlock -Level $Level -Sites $Sites -DelayHours $delay -Apps $Apps -Words $Words -UserSid $sid -Schedules $Schedules -ScheduleSites $ScheduleSites }
    catch { $err = $_.Exception.Message }
    Set-Busy $false
    if ($err) {
        [void](Show-Msg "Setup failed: $err`r`n`r`nIf your antivirus blocked it, allow FocusGuard and run it again." 'Error')
    } else {
        $extra = ''
        if ($script:StepErrors.Count -gt 0) { $extra = "`r`n`r`nSome parts reported problems (the guard will keep retrying):`r`n- " + ($script:StepErrors.ToArray() -join "`r`n- ") }
        $ui.Sites.Text = ''
        $ui.Apps.Text = ''
        $ui.Words.Text = ''
        $ui.Schedule.Text = ''
        $ui.ScheduleSites.Text = ''
        $done = $(if ($delay -gt 0) { 'Done. FocusGuard is on.' } else { "Done. Adult sites are blocked until $(Format-Local $unlock)." })
        [void](Show-Msg ($done + "`r`n`r`nRestart your browsers so they pick up the new settings. The FocusGuard shortcut on your desktop shows the status." + $extra) 'Information')
    }
    Update-Panel
}

function Invoke-ApplyClick {
    $ui = $script:ui
    $sites = Get-SitesFromText $ui.Sites.Text
    $apps = Get-AppsFromText $ui.Apps.Text
    $words = Get-WordsFromText $ui.Words.Text
    $scheds = Get-SchedulesFromText $ui.Schedule.Text
    $schedSites = Get-SitesFromText $ui.ScheduleSites.Text
    if ($scheds.Invalid.Count -gt 0) {
        $ui.Tabs.SelectedTab = $ui.TabSched
        [void](Show-Msg ("These times can't be used:`r`n`r`n" + ($scheds.Invalid -join "`r`n") + "`r`n`r`nUse 24-hour times like 17:00-19:00.") 'Warning')
        return
    }
    if ($schedSites.Invalid.Count -gt 0) {
        $ui.Tabs.SelectedTab = $ui.TabSched
        [void](Show-Msg ("These sites can't be used:`r`n`r`n" + ($schedSites.Invalid -join "`r`n") + "`r`n`r`nType website addresses like youtube.com.") 'Warning')
        return
    }
    if ($sites.Invalid.Count -gt 0) {
        $ui.Tabs.SelectedTab = $ui.TabSites
        [void](Show-Msg ("These don't look like website addresses:`r`n`r`n" + ($sites.Invalid -join "`r`n") + "`r`n`r`nFix or remove them and try again.") 'Warning')
        return
    }
    if ($apps.Invalid.Count -gt 0) {
        $ui.Tabs.SelectedTab = $ui.TabApps
        [void](Show-Msg ("These programs can't be blocked:`r`n`r`n" + ($apps.Invalid -join "`r`n") + "`r`n`r`nWindows programs and FocusGuard itself can't be blocked. Type a name like Telegram, or press Add app...") 'Warning')
        return
    }
    if ($words.Invalid.Count -gt 0) {
        $ui.Tabs.SelectedTab = $ui.TabWords
        [void](Show-Msg ("These words can't be used:`r`n`r`n" + ($words.Invalid -join "`r`n") + "`r`n`r`nUse only letters and numbers, at least 3 characters. Very common words, like google or the, can't be used.") 'Warning')
        return
    }
    $level = $(if ($ui.Strict.Checked) { 'Strict' } else { 'Standard' })
    $st = Read-State
    if (-not $st) { Invoke-StartLock $level $sites.Valid $apps.Valid $words.Valid $scheds.Valid $schedSites.Valid; return }

    $req = @{}
    $changes = New-Object 'System.Collections.Generic.List[string]'
    $days = [int]$ui.Days.Value
    if ([int]$st.DelayHours -gt 0) {
        $want = $script:DelayChoices[[Math]::Max(0, $ui.Delay.SelectedIndex)]
        if ($want -lt [int]$st.DelayHours) {
            [void](Show-Msg 'The wait can only be made longer, not shorter.' 'Information')
            $script:PanelInstalled = $null
            Update-Panel
            return
        }
        if ($want -gt [int]$st.DelayHours) { $req.DelayHours = $want; $changes.Add('Turning it off will take ' + (Format-DelayChoice $want)) }
    } elseif ($days -gt 0) {
        $base = $st.UnlockUtc
        $now = Get-UtcNow
        if ($base -lt $now) { $base = $now }
        $newEnd = $base.AddDays($days)
        $req.ExtendToUtc = Format-Utc $newEnd
        $changes.Add('Lock ends ' + (Format-Local $newEnd))
    }
    if ($level -eq 'Strict' -and $st.Level -ne 'Strict') { $req.Level = 'Strict'; $changes.Add('Switch to Strict') }
    $newSites = @($sites.Valid | Where-Object { @($st.ExtraSites) -notcontains $_ })
    if ($newSites.Count -gt 0) { $req.AddSites = [string[]]$newSites; $changes.Add('Also block sites: ' + ($newSites -join ', ')) }
    $newApps = @($apps.Valid | Where-Object { @($st.BlockedApps) -notcontains $_ })
    if ($newApps.Count -gt 0) { $req.AddApps = [string[]]$newApps; $changes.Add('Also block apps: ' + ($newApps -join ', ')) }
    $newWords = @($words.Valid | Where-Object { @($st.BlockedWords) -notcontains $_ })
    if ($newWords.Count -gt 0) { $req.AddWords = [string[]]$newWords; $changes.Add('Also block words: ' + ($newWords -join ', ')) }
    $newScheds = @($scheds.Valid | Where-Object { @($st.Schedules) -notcontains $_ })
    if ($newScheds.Count -gt 0) { $req.AddSchedules = [string[]]$newScheds; $changes.Add('Schedule: ' + ($newScheds -join ', ')) }
    $newSchedSites = @($schedSites.Valid | Where-Object { @($st.ScheduleSites) -notcontains $_ })
    if ($newSchedSites.Count -gt 0) { $req.AddScheduleSites = [string[]]$newSchedSites; $changes.Add('Schedule sites: ' + ($newSchedSites -join ', ')) }
    if ($changes.Count -eq 0) {
        [void](Show-Msg 'Nothing to change. Make the lock longer, pick Strict, or add sites, apps or words.' 'Information')
        return
    }
    if ((Show-Msg ("Apply these changes? You can't undo them.`r`n`r`n- " + ($changes.ToArray() -join "`r`n- ")) 'Question' 'YesNo') -ne 'Yes') { return }
    $t0 = Get-UtcNow
    Set-Busy $true 'Applying...'
    $done = $false
    $err = $null
    try { Send-Request $req; [void](Start-Enforcer); $done = Wait-Applied $t0 90 } catch { $err = $_.Exception.Message }
    Set-Busy $false
    if ($err) { [void](Show-Msg "Couldn't send the change: $err" 'Error') }
    else {
        $ui.Sites.Text = ''
        $ui.Apps.Text = ''
        $ui.Words.Text = ''
        $ui.Schedule.Text = ''
        $ui.ScheduleSites.Text = ''
        if ($done) { [void](Show-Msg 'Applied.' 'Information') }
        else { [void](Show-Msg 'Saved. It will be applied within a minute.' 'Information') }
    }
    $script:PanelInstalled = $null   # reset the input fields
    Update-Panel
}

# Time-delay lock: start the wait, cancel it, or (when ready) turn FocusGuard off.
function Invoke-TurnOffClick($State) {
    $ds = Get-DelayStatus $State (Get-PanelNow)
    if ($ds -eq 'Waiting') {
        if ((Show-Msg 'Cancel the turn-off request? FocusGuard stays on.' 'Question' 'YesNo') -ne 'Yes') { return }
        $req = @{ CancelDelay = $true }
        $busy = 'Cancelling...'
    } elseif ($ds -eq 'Ready') {
        if ((Show-Msg 'Turn off FocusGuard now and put your internet settings back to normal?' 'Question' 'YesNo') -ne 'Yes') { return }
        $req = @{ Uninstall = $true }
        $busy = 'Turning off... (checking the real time online first)'
    } else {
        $text = "Start the turn-off wait?`r`n`r`nFocusGuard stays on for $(Format-DelayChoice ([int]$State.DelayHours)). Then you have 24 hours to turn it off. You can cancel while you wait."
        if ((Show-Msg $text 'Question' 'YesNo') -ne 'Yes') { return }
        $req = @{ StartDelay = $true }
        $busy = 'Starting the wait... (checking the real time online)'
    }
    $t0 = Get-UtcNow
    Set-Busy $true $busy
    $res = $null
    try { Send-Request $req; [void](Start-Enforcer); $res = Wait-Removal $t0 120 } catch { $res = "Error: $($_.Exception.Message)" }
    Set-Busy $false
    if ($res -eq 'removed') {
        [void](Show-Msg 'FocusGuard is turned off and removed. Restart your browsers.' 'Information')
        $script:ui.Form.Close()
        return
    }
    if ($res) { [void](Show-Msg $res 'Information') }
    else { [void](Show-Msg 'Still working on it. Wait a minute, then press Refresh.' 'Information') }
    $script:PanelInstalled = $null
    Update-Panel
}

function Invoke-UninstallClick {
    $st = Read-State
    if (-not $st) { [void](Show-Msg 'FocusGuard is not installed.' 'Information'); Update-Panel; return }
    if ([int]$st.DelayHours -gt 0) { Invoke-TurnOffClick $st; return }
    $left = $st.UnlockUtc - (Get-UtcNow)
    if ($left.TotalSeconds -gt 0) {
        [void](Show-Msg "Still locked for $(Format-Remaining $left) - until $(Format-Local $st.UnlockUtc).`r`n`r`nFocusGuard can't be removed before then. You set this up for a reason." 'Information')
        return
    }
    if ((Show-Msg 'The lock period is over. Remove FocusGuard and put your internet settings back to normal?' 'Question' 'YesNo') -ne 'Yes') { return }
    $t0 = Get-UtcNow
    Set-Busy $true 'Removing... (checking the real date online first)'
    $res = $null
    try { Send-Request @{ Uninstall = $true }; [void](Start-Enforcer); $res = Wait-Removal $t0 120 } catch { $res = "Error: $($_.Exception.Message)" }
    Set-Busy $false
    if ($res -eq 'removed') {
        [void](Show-Msg 'FocusGuard has been removed. Restart your browsers.' 'Information')
        $script:ui.Form.Close()
        return
    }
    if ($res) { [void](Show-Msg $res 'Warning') }
    else { [void](Show-Msg 'Still working on it. Wait a minute, then open FocusGuard again to check.' 'Information') }
    Update-Panel
}

# TEST BUILD ONLY: switch all blocking off, or back on. The guard applies it within a minute.
function Invoke-TestToggleClick {
    $ui = $script:ui
    $off = -not (Test-BlockingOff)
    $t0 = Get-UtcNow
    Set-Busy $true 'TEST BUILD: switching blocking...'
    try { Send-Request @{ TestBlocking = $(if ($off) { 'off' } else { 'on' }) }; [void](Start-Enforcer); $done = Wait-Applied $t0 90 } catch { $done = $false }
    Set-Busy $false
    $script:PanelInstalled = $null
    Update-Panel
    if ($done) { [void](Show-Msg ('TEST BUILD: blocking is now ' + $(if ($off) { 'OFF' } else { 'ON' }) + '.') 'Information') }
    else { [void](Show-Msg 'Sent. It will be applied within a minute.' 'Information') }
}

# "Add app..." - pick a program; only its file name is kept.
function Invoke-AddAppClick {
    $ui = $script:ui
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = 'Pick a program to block'
    $dlg.Filter = 'Programs (*.exe)|*.exe'
    $dlg.InitialDirectory = $script:ProgFiles
    try {
        if ($dlg.ShowDialog($ui.Form) -ne [System.Windows.Forms.DialogResult]::OK) { return }
        $n = ConvertTo-AppName $dlg.FileName
        if (-not $n) { [void](Show-Msg "This program can't be blocked. Windows programs and FocusGuard itself can't be blocked." 'Warning'); return }
        if ((Get-AppsFromText $ui.Apps.Text).Valid -notcontains $n) {
            $t = $ui.Apps.Text.TrimEnd()
            $ui.Apps.Text = $(if ($t) { $t + "`r`n" + $n } else { $n })
        }
    } finally { $dlg.Dispose() }
}

function New-ListBox($Parent, [int]$X, [int]$Y, [int]$W, [int]$H) {
    $t = New-Ctl 'TextBox' $Parent $X $Y $W $H ''
    $t.Multiline = $true
    $t.AcceptsReturn = $true
    $t.ScrollBars = 'Vertical'
    return $t
}

function New-TabPage($Tabs, [string]$Text) {
    $p = New-Object System.Windows.Forms.TabPage
    $p.Text = $Text
    $p.UseVisualStyleBackColor = $true
    [void]$Tabs.TabPages.Add($p)
    return $p
}

function Show-Panel {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()

    $script:ui = @{}
    $ui = $script:ui
    $script:PanelInstalled = $null
    $script:Busy = $false
    $dim = [System.Drawing.Color]::DimGray

    $form = New-Object System.Windows.Forms.Form
    $form.Text = $(if ($script:TestBuild) { 'FocusGuard (TEST BUILD)' } else { 'FocusGuard' })
    $form.StartPosition = 'CenterScreen'
    $form.FormBorderStyle = 'FixedSingle'
    $form.MaximizeBox = $false
    $form.ClientSize = New-Object System.Drawing.Size(560, 520)
    $form.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $form.BackColor = [System.Drawing.Color]::White
    $ui.Form = $form

    $ui.Head = New-Ctl 'Label' $form 18 8 520 30 'FocusGuard'
    $ui.Head.Font = New-Object System.Drawing.Font('Segoe UI', 16, [System.Drawing.FontStyle]::Bold)
    $ui.Sub = New-Ctl 'Label' $form 21 38 520 18 'Blocks adult websites, and the apps and words you choose.'
    $ui.Sub.ForeColor = $dim
    $ui.Status = New-Ctl 'Label' $form 20 58 520 40 ''
    $ui.Status.Font = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
    $ui.Report = New-Ctl 'TextBox' $form 20 100 520 122 ''
    $ui.Report.Multiline = $true
    $ui.Report.ReadOnly = $true
    $ui.Report.TabStop = $false
    $ui.Report.ScrollBars = 'Vertical'
    $ui.Report.BorderStyle = 'FixedSingle'
    $ui.Report.BackColor = [System.Drawing.Color]::FromArgb(246, 246, 246)
    $ui.Report.Font = New-Object System.Drawing.Font('Consolas', 9)

    $grp = New-Ctl 'GroupBox' $form 20 228 520 244 'Lock settings'
    # How to lock. Its own panel, so these two choices don't mix with the level choice.
    $how = New-Ctl 'Panel' $grp 8 18 504 52
    $ui.ByDate = New-Ctl 'RadioButton' $how 6 2 108 24 'Until a date:'
    $ui.Days = New-Ctl 'NumericUpDown' $how 116 3 56 22
    $ui.Days.Maximum = $script:MaxDays
    $ui.Days.Minimum = 0
    $ui.DaysLbl2 = New-Ctl 'Label' $how 176 6 36 18 'days'
    $ui.Until = New-Ctl 'Label' $how 214 6 286 18 ''
    $ui.Until.ForeColor = $dim
    $ui.ByDelay = New-Ctl 'RadioButton' $how 6 27 108 24 'Time delay:'
    $ui.DelayLbl = New-Ctl 'Label' $how 116 31 116 18 'turning it off takes'
    $ui.Delay = New-Ctl 'ComboBox' $how 234 28 92 22
    $ui.Delay.DropDownStyle = 'DropDownList'
    foreach ($h in $script:DelayChoices) { [void]$ui.Delay.Items.Add((Format-DelayChoice $h)) }
    $ui.DelayNote = New-Ctl 'Label' $how 332 31 168 18 ''
    $ui.DelayNote.ForeColor = $dim

    $lvl = New-Ctl 'Panel' $grp 8 72 504 26
    $ui.LevelLbl = New-Ctl 'Label' $lvl 6 5 42 18 'Level:'
    $ui.Std = New-Ctl 'RadioButton' $lvl 50 1 90 24 'Standard'
    $ui.Strict = New-Ctl 'RadioButton' $lvl 144 1 356 24 'Strict - blocks more (VPN sites, Reddit, more words)'

    $ui.Tabs = New-Ctl 'TabControl' $grp 14 100 492 102
    $ui.TabSites = New-TabPage $ui.Tabs 'Sites'
    $ui.SitesLbl = New-Ctl 'Label' $ui.TabSites 4 4 470 16 ''
    $ui.Sites = New-ListBox $ui.TabSites 4 22 472 48
    $ui.TabApps = New-TabPage $ui.Tabs 'Apps'
    $ui.AppsLbl = New-Ctl 'Label' $ui.TabApps 4 4 370 16 ''
    $ui.AddApp = New-Ctl 'Button' $ui.TabApps 380 1 96 22 'Add app...'
    $ui.Apps = New-ListBox $ui.TabApps 4 26 472 44
    $ui.TabWords = New-TabPage $ui.Tabs 'Words'
    $ui.WordsLbl = New-Ctl 'Label' $ui.TabWords 4 4 470 16 ''
    $ui.Words = New-ListBox $ui.TabWords 4 22 472 48
    $ui.TabSched = New-TabPage $ui.Tabs 'Schedule'
    $ui.SchedLbl = New-Ctl 'Label' $ui.TabSched 4 4 470 16 'Times to block, e.g. 17:00-19:00 (PC time). Separate with commas.'
    $ui.Schedule = New-Ctl 'TextBox' $ui.TabSched 4 22 472 22 ''
    $ui.SchedSitesLbl = New-Ctl 'Label' $ui.TabSched 4 48 470 16 'Sites to block in those times (blank = YouTube). Separate with commas.'
    $ui.ScheduleSites = New-Ctl 'TextBox' $ui.TabSched 4 66 472 22 ''

    $ui.Apply = New-Ctl 'Button' $grp 14 206 150 30 'Start lock'
    $ui.Rule = New-Ctl 'Label' $grp 172 206 334 32 'You can make it longer or stricter later - never shorter or weaker.'
    $ui.Rule.ForeColor = $dim

    $ui.Refresh = New-Ctl 'Button' $form 20 480 90 30 'Refresh'
    $ui.Uninstall = New-Ctl 'Button' $form 118 480 150 30 'Uninstall'
    $ui.Close = New-Ctl 'Button' $form 440 480 100 30 'Close'
    # TEST BUILD ONLY: this button does not exist in the release build.
    if ($script:TestBuild) { $ui.TestToggle = New-Ctl 'Button' $form 276 480 150 30 'TEST: blocking ON' }

    $ui.Days.Add_ValueChanged({ Update-UntilLabel })
    $ui.ByDate.Add_CheckedChanged({ Update-LockTypeControls })
    $ui.ByDelay.Add_CheckedChanged({ Update-LockTypeControls })
    $ui.AddApp.Add_Click({ try { Invoke-AddAppClick } catch { [void](Show-Msg "Something went wrong: $($_.Exception.Message)" 'Error') } })
    $ui.Apply.Add_Click({ try { Invoke-ApplyClick } catch { Set-Busy $false; [void](Show-Msg "Something went wrong: $($_.Exception.Message)" 'Error') } })
    $ui.Uninstall.Add_Click({ try { Invoke-UninstallClick } catch { Set-Busy $false; [void](Show-Msg "Something went wrong: $($_.Exception.Message)" 'Error') } })
    $ui.Refresh.Add_Click({ Update-Panel })
    if ($script:TestBuild) { $ui.TestToggle.Add_Click({ try { Invoke-TestToggleClick } catch { Set-Busy $false; [void](Show-Msg "Something went wrong: $($_.Exception.Message)" 'Error') } }) }
    $ui.Close.Add_Click({ $script:ui.Form.Close() })

    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 30000
    $timer.Add_Tick({ try { Update-Panel -Quiet } catch { } })

    $form.Add_Shown({ Update-Panel })
    $timer.Start()
    [void]$form.ShowDialog()
    $timer.Stop()
    $timer.Dispose()
}

# ---------------------------------------------------------------- entry point
if ($Mode -eq 'Lib') { return }   # dev\Test-Logic.ps1 loads the functions only

if ($Mode -eq 'Helper') {
    try { Start-Helper } catch { Write-HelperLog ('start: ' + $_.Exception.Message) }
    exit 0
}

if ($Mode -eq 'Enforce') {
    if (-not (Enter-Lock 0)) { exit 0 }   # the other guard task is mid-run
    try { [void](Invoke-EnforceCycle) }
    catch { Write-Log "guard cycle failed: $($_.Exception.Message)" }
    finally { Exit-Lock }
    exit 0
}

if (-not (Test-IsAdmin)) {
    Start-Process -FilePath (Join-Path $script:SysRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -Verb RunAs `
        -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', ('"{0}"' -f $PSCommandPath))
    exit 0
}

try { Show-Panel }
catch {
    Add-Type -AssemblyName System.Windows.Forms
    [void][System.Windows.Forms.MessageBox]::Show("FocusGuard hit an error:`r`n`r`n$($_.Exception.Message)", 'FocusGuard')
}
