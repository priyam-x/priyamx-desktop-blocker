<#
    FocusGuard logic tests. Safe: changes nothing on the PC.
    Run:  powershell -NoProfile -ExecutionPolicy Bypass -File dev\Test-Logic.ps1
    Loads FocusGuard.ps1 in Lib mode (defines its functions, runs nothing)
    and checks the pure logic. Prints PASS/FAIL per check, then ALL PASS.
#>
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot

# Outside Windows (the Linux dev box) there is no C: drive: map one to a temp folder.
if ($IsLinux -or $IsMacOS) {
    $fake = Join-Path ([IO.Path]::GetTempPath()) 'fg-test-c'
    [void](New-Item -ItemType Directory -Force -Path $fake)
    if (-not (Get-PSDrive -Name C -ErrorAction SilentlyContinue)) {
        [void](New-PSDrive -Name C -PSProvider FileSystem -Root $fake -Scope Global)
    }
    $env:SystemRoot = 'C:\Windows'; $env:ProgramW6432 = 'C:\Program Files'; $env:ProgramData = 'C:\ProgramData'
}
. (Join-Path (Split-Path -Parent $here) 'FocusGuard.ps1') -Mode Lib
$ErrorActionPreference = 'Stop'

# Safety: point every data path at a temp folder and cut off the registry and
# Task Scheduler, so these tests never read or change a real FocusGuard install.
$script:TestDir = Join-Path ([IO.Path]::GetTempPath()) ('fg-test-' + [Guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Force -Path $script:TestDir)
$script:DataDir    = $script:TestDir
$script:InboxDir   = Join-Path $script:TestDir 'inbox'
[void](New-Item -ItemType Directory -Force -Path $script:InboxDir)
$script:ConfigPath = Join-Path $script:TestDir 'config.json'
$script:StatusPath = Join-Path $script:InboxDir 'status.json'
$script:LogPath    = Join-Path $script:TestDir 'log.txt'
$script:BeatDir    = Join-Path $script:TestDir 'beat'
$script:TestOffFlagPath = Join-Path $script:TestDir 'test-blocking-off.flag'
function Open-HKLM { throw 'tests: no registry' }
function Get-TaskService { throw 'tests: no Task Scheduler' }
# Request owners are checked with Windows file security, which doesn't exist here: trust them by
# default, and the owner-check tests below switch this off.
$script:TrustRequests = $true
function Test-RequestWriterTrusted([string]$Path) { return $script:TrustRequests }

$script:Failed = 0
function Assert-Equal([string]$Name, $Actual, $Expected) {
    $a = ConvertTo-Json -InputObject $Actual -Compress -Depth 6
    $e = ConvertTo-Json -InputObject $Expected -Compress -Depth 6
    if ($a -ceq $e) { Write-Host "PASS $Name" }
    else { Write-Host "FAIL $Name : got $a, expected $e"; $script:Failed++ }
}

# ---------------------------------------------------------------- sites and hosts (ported from test_hosts_logic.py)
$siteCases = [ordered]@{
    'https://www.Reddit.com/r/x?y=1' = 'reddit.com'
    'reddit.com'                     = 'reddit.com'
    '*.example.org'                  = 'example.org'
    'x.com:443'                      = 'x.com'
    'localhost'                      = $null
    '1.2.3.4'                        = $null
}
foreach ($k in $siteCases.Keys) { Assert-Equal "ConvertTo-SiteName '$k'" (ConvertTo-SiteName $k) $siteCases[$k] }
Assert-Equal 'Remove-HostsSection removes a built section' (Remove-HostsSection (Build-HostsSection @('a.com'))) ''

# ---------------------------------------------------------------- state: merge, task description, save/read
function New-Utc([int]$Y, [int]$Mo, [int]$D, [int]$H = 0, [int]$Mi = 0) { New-Object DateTime($Y, $Mo, $D, $H, $Mi, 0, [DateTimeKind]::Utc) }
function New-Copy($Unlock, [string]$Level = 'Standard', [int]$Delay = 0, $Pending = $null, [bool]$Known = $true,
                  [string[]]$Apps = @(), [string[]]$Words = @(), [string[]]$Users = @(), [string[]]$Sites = @()) {
    [pscustomobject]@{ Unlock = $Unlock; Level = $Level; Sites = $Sites; Apps = $Apps; Words = $Words; Users = $Users
                       Installed = $null; Delay = $Delay; PendingKnown = $Known; Pending = $Pending }
}
$jan = New-Utc 2027 1 1; $feb = New-Utc 2027 2 1
$t1 = New-Utc 2027 1 5 10; $t2 = New-Utc 2027 1 6 10

$m = Merge-States @((New-Copy $jan 'Standard' 24 -Apps @('a.exe') -Users @('S-1-5-21-1')), (New-Copy $feb 'Strict' 72 -Apps @('b.exe') -Words @('hot girls')))
Assert-Equal 'merge: latest date wins' (Format-Utc $m.UnlockUtc) '2027-02-01T00:00:00Z'
Assert-Equal 'merge: Strict wins' $m.Level 'Strict'
Assert-Equal 'merge: longest delay wins' $m.DelayHours 72
Assert-Equal 'merge: apps from both copies' $m.BlockedApps @('a.exe', 'b.exe')
Assert-Equal 'merge: words kept' $m.BlockedWords @('hot girls')
Assert-Equal 'merge: users kept' $m.ProtectedUsers @('S-1-5-21-1')
Assert-Equal 'merge: delay capped at 168' (Merge-States @((New-Copy $jan -Delay 500))).DelayHours 168
Assert-Equal 'merge: no dated copy -> nothing' (Merge-States @((New-Copy $null))) $null

Assert-Equal 'pending: both copies agree' (Format-Utc (Merge-States @((New-Copy $jan -Delay 48 -Pending $t1), (New-Copy $jan -Delay 48 -Pending $t1))).PendingStartUtc) (Format-Utc $t1)
Assert-Equal 'pending: one copy has none -> none' (Merge-States @((New-Copy $jan -Delay 48 -Pending $t1), (New-Copy $jan -Delay 48))).PendingStartUtc $null
Assert-Equal 'pending: copies differ -> later start' (Format-Utc (Merge-States @((New-Copy $jan -Delay 48 -Pending $t1), (New-Copy $jan -Delay 48 -Pending $t2))).PendingStartUtc) (Format-Utc $t2)
Assert-Equal 'pending: task description copy never counts' (Format-Utc (Merge-States @((New-Copy $jan -Delay 48 -Pending $t1), (New-Copy $jan -Delay 48 -Pending $t1), (New-Copy $jan -Delay 48 -Known $false))).PendingStartUtc) (Format-Utc $t1)

$old = Merge-States @([pscustomobject]@{ Unlock = $jan; Level = 'Standard'; Sites = @('x.com'); Installed = $null })
Assert-Equal 'old config: no apps' $old.BlockedApps @()
Assert-Equal 'old config: no words' $old.BlockedWords @()
Assert-Equal 'old config: no users' $old.ProtectedUsers @()
Assert-Equal 'old config: delay 0' $old.DelayHours 0
Assert-Equal 'old config: no pending' $old.PendingStartUtc $null
Assert-Equal 'old config: sites kept' $old.ExtraSites @('x.com')

$d = ConvertFrom-TaskDescription 'Keeps adult websites blocked until the lock date. Part of FocusGuard. lock=2027-01-01T00:00:00Z;level=Strict'
Assert-Equal 'task description, old form: date' (Format-Utc $d.Unlock) '2027-01-01T00:00:00Z'
Assert-Equal 'task description, old form: level' $d.Level 'Strict'
Assert-Equal 'task description, old form: delay 0' $d.Delay 0
Assert-Equal 'task description: pending not known' $d.PendingKnown $false
Assert-Equal 'task description, new form: delay' (ConvertFrom-TaskDescription 'x lock=2027-01-01T00:00:00Z;level=Standard;delay=48').Delay 48
Assert-Equal 'task description: garbage -> nothing' (ConvertFrom-TaskDescription 'hello') $null
$s = [pscustomobject]@{ UnlockUtc = $feb; Level = 'Strict'; DelayHours = 72 }
$d = ConvertFrom-TaskDescription (Get-TaskDescription $s)
Assert-Equal 'task description round trip' @((Format-Utc $d.Unlock), $d.Level, $d.Delay) @('2027-02-01T00:00:00Z', 'Strict', 72)

$s = [pscustomobject]@{ UnlockUtc = $jan; Level = 'Strict'; ExtraSites = [string[]]@('x.com'); InstalledUtc = $jan; DelayHours = 48
                        PendingStartUtc = $t1; BlockedApps = [string[]]@('telegram.exe'); BlockedWords = [string[]]@('hot girls')
                        ProtectedUsers = [string[]]@('S-1-5-21-7') }
Save-State $s
$r = Read-State
Assert-Equal 'save/read: date and level' @((Format-Utc $r.UnlockUtc), $r.Level) @('2027-01-01T00:00:00Z', 'Strict')
Assert-Equal 'save/read: delay' $r.DelayHours 48
Assert-Equal 'save/read: pending' (Format-Utc $r.PendingStartUtc) (Format-Utc $t1)
Assert-Equal 'save/read: apps, words, users, sites' @($r.BlockedApps + $r.BlockedWords + $r.ProtectedUsers + $r.ExtraSites) @('telegram.exe', 'hot girls', 'S-1-5-21-7', 'x.com')
$s.PendingStartUtc = $null
Save-State $s
Assert-Equal 'save/read: pending cleared' (Read-State).PendingStartUtc $null

# ---------------------------------------------------------------- apps and words: cleaning
$appCases = [ordered]@{
    'Telegram'                                         = 'telegram.exe'
    'C:\Program Files\Telegram Desktop\Telegram.exe' = 'telegram.exe'
    '"C:\Games\Steam\steam.exe"'                      = 'steam.exe'
    'explorer'                                         = $null
    'powershell.exe'                                   = $null
    'cmd'                                              = $null
    'C:\Windows\notepad.exe'                           = $null
    'FocusGuard.bat'                                   = $null
    'focusguard'                                       = $null
    'Telegram.lnk'                                     = $null
    '..\x'                                             = $null
    ''                                                 = $null
}
foreach ($k in $appCases.Keys) { Assert-Equal "ConvertTo-AppName '$k'" (ConvertTo-AppName $k) $appCases[$k] }
$p = Get-AppsFromText "Telegram`r`nexplorer`r`n`r`ntelegram.exe`r`nDiscord"
Assert-Equal 'Get-AppsFromText valid' $p.Valid @('telegram.exe', 'discord.exe')
Assert-Equal 'Get-AppsFromText invalid' $p.Invalid @('explorer')

$wordCases = [ordered]@{
    '  Hot  Girls ' = 'hot girls'
    'PORN'          = 'porn'
    'ab'            = $null
    'the'           = $null
    'google'        = $null
    'New Tab'       = $null
    'p*rn'          = $null
    ('caf' + [char]0xE9) = $null
}
foreach ($k in $wordCases.Keys) { Assert-Equal "ConvertTo-BlockWord '$k'" (ConvertTo-BlockWord $k) $wordCases[$k] }
$p = Get-WordsFromText "hot girls, the`r`nporn`r`n,,`r`nporn"
Assert-Equal 'Get-WordsFromText valid' $p.Valid @('hot girls', 'porn')
Assert-Equal 'Get-WordsFromText invalid' $p.Invalid @('the')

# ---------------------------------------------------------------- titles: whole-word matching
$w = [string[]]@('porn', 'sex', 'anal', 'cunt', 'hot girls')
Assert-Equal 'title key' (ConvertTo-TitleKey 'Hot-Girls 2026 | Site') ' hot girls 2026 site '
Assert-Equal 'match: search page' (Find-BlockedWord 'free PORN videos - Google Search' $w) 'porn'
Assert-Equal 'match: punctuation' (Find-BlockedWord 'porn!!! - Microsoft Edge' $w) 'porn'
Assert-Equal 'match: phrase across a dash' (Find-BlockedWord 'Hot-Girls 2026 | site' $w) 'hot girls'
Assert-Equal 'no match: Sussex' (Find-BlockedWord 'Sussex weather - Google Search' $w) $null
Assert-Equal 'no match: Essex' (Find-BlockedWord 'Essex county' $w) $null
Assert-Equal 'no match: Middlesex' (Find-BlockedWord 'Middlesex University' $w) $null
Assert-Equal 'no match: analysis' (Find-BlockedWord 'analysis of data' $w) $null
Assert-Equal 'no match: Scunthorpe' (Find-BlockedWord 'Scunthorpe United' $w) $null
Assert-Equal 'no match: empty title' (Find-BlockedWord '' $w) $null

$std = Get-BlockWords ([pscustomobject]@{ Level = 'Standard'; BlockedWords = [string[]]@('hot girls') })
$str = Get-BlockWords ([pscustomobject]@{ Level = 'Strict'; BlockedWords = [string[]]@() })
Assert-Equal 'Standard words: porn, hentai, own word; not sex' @(($std -contains 'porn'), ($std -contains 'hentai'), ($std -contains 'hot girls'), ($std -contains 'sex')) @($true, $true, $true, $false)
Assert-Equal 'Strict words add sex and nude' @(($str -contains 'porn'), ($str -contains 'sex'), ($str -contains 'nude')) @($true, $true, $true)
$builtIn = @($script:WordsStandard + $script:WordsStrictExtra)
Assert-Equal 'built-in words are all valid own-word format' @($builtIn | Where-Object { (ConvertTo-BlockWord $_) -ne $_ }) @()
Assert-Equal 'browsers known' @(($script:BrowserProcs -contains 'chrome'), ($script:BrowserProcs -contains 'msedge'), ($script:BrowserProcs -contains 'firefox')) @($true, $true, $true)

# ---------------------------------------------------------------- time delay: status, removal rule, requests
function New-State([int]$Delay = 48, $Pending = $null, $Unlock = $null) {
    if ($null -eq $Unlock) { $Unlock = New-Utc 2027 1 1 }
    [pscustomobject]@{ UnlockUtc = $Unlock; Level = 'Standard'; ExtraSites = [string[]]@(); InstalledUtc = $Unlock
                       DelayHours = $Delay; PendingStartUtc = $Pending; BlockedApps = [string[]]@(); BlockedWords = [string[]]@()
                       ProtectedUsers = [string[]]@('S-1-5-21-1'); Schedules = [string[]]@(); ScheduleSites = [string[]]@() }
}
$t0 = New-Utc 2027 3 1 12
$p = New-State 48 $t0
Assert-Equal 'delay: waiting at 47h' (Get-DelayStatus $p $t0.AddHours(47)) 'Waiting'
Assert-Equal 'delay: ready at 48h' (Get-DelayStatus $p $t0.AddHours(48)) 'Ready'
Assert-Equal 'delay: ready at 71h59m' (Get-DelayStatus $p $t0.AddHours(71).AddMinutes(59)) 'Ready'
Assert-Equal 'delay: expired at 72h' (Get-DelayStatus $p $t0.AddHours(72)) 'Expired'
Assert-Equal 'delay: none without a request' (Get-DelayStatus (New-State 48) $t0) 'None'
Assert-Equal 'delay: none in date mode' (Get-DelayStatus (New-State 0 $t0) $t0) 'None'

$feb = New-Utc 2027 2 1
Assert-Equal 'removal: date mode before the date' (Test-RemovalAllowed (New-State 0 $null $feb) (New-Utc 2027 1 20)) $false
Assert-Equal 'removal: date mode after the date' (Test-RemovalAllowed (New-State 0 $null $feb) (New-Utc 2027 2 2)) $true
Assert-Equal 'removal: delay mode, ready' (Test-RemovalAllowed $p $t0.AddHours(49)) $true
Assert-Equal 'removal: delay mode, still waiting' (Test-RemovalAllowed $p $t0.AddHours(47)) $false
Assert-Equal 'removal: delay mode, ran out' (Test-RemovalAllowed $p $t0.AddHours(73)) $false
Assert-Equal 'removal: delay mode, no request' (Test-RemovalAllowed (New-State 48) $t0) $false
Assert-Equal 'removal: no internet time' (Test-RemovalAllowed $p $null) $false
Assert-Equal 'clock trick: PC clock says ready' (Get-DelayStatus $p $t0.AddHours(49)) 'Ready'
Assert-Equal 'clock trick: internet time says waiting -> refused' (Test-RemovalAllowed $p $t0.AddHours(10)) $false

Assert-Equal 'message: no internet' (Get-RemovalMessage $p $null) "Couldn't turn off FocusGuard: no internet to check the real time. Connect and try again."
Assert-Equal 'message: date lock' (Get-RemovalMessage (New-State 0 $null $feb) (New-Utc 2027 1 20)) ('Still locked until ' + (Format-Local $feb) + '.')
Assert-Equal 'message: waiting' (Get-RemovalMessage $p $t0.AddHours(16).AddMinutes(48)) 'Still waiting: 31h 12m left.'
Assert-Equal 'message: ran out' (Get-RemovalMessage $p $t0.AddHours(73)) 'That request ran out. Ask again to start a new wait.'
Assert-Equal 'message: no request yet' (Get-RemovalMessage (New-State 48) $t0) 'Start the turn-off wait first.'
Assert-Equal 'hours left format' @((Format-HoursLeft ([TimeSpan]::FromMinutes(31 * 60 + 12))), (Format-HoursLeft ([TimeSpan]::FromHours(23))), (Format-HoursLeft ([TimeSpan]::FromMinutes(45)))) @('31h 12m', '23h', '45m')

$e = New-State 48 $t0
Assert-Equal 'expired request: kept while ready' @((Clear-ExpiredRequest $e $t0.AddHours(50)), (Format-Utc $e.PendingStartUtc)) @($false, (Format-Utc $t0))
Assert-Equal 'expired request: cleared after the window' @((Clear-ExpiredRequest $e $t0.AddHours(72)), $e.PendingStartUtc) @($true, $null)

function Invoke-TestInbox($State, [hashtable]$Request, [scriptblock]$Net) {
    Get-ChildItem -LiteralPath $script:InboxDir -Filter 'request-*.json' | Remove-Item -Force
    Send-Request $Request
    return (Invoke-Inbox $State $Net)
}
$s = New-State 48
$r = Invoke-TestInbox $s @{ StartDelay = $true } { $null }
Assert-Equal 'StartDelay without internet: no wait' $s.PendingStartUtc $null
Assert-Equal 'StartDelay without internet: message' ($r.Messages -contains 'Connect to the internet to start the wait.') $true
[void](Invoke-TestInbox $s @{ StartDelay = $true } { $t0 })
Assert-Equal 'StartDelay: wait starts at internet time' (Format-Utc $s.PendingStartUtc) (Format-Utc $t0)
[void](Invoke-TestInbox $s @{ StartDelay = $true } { $t0.AddHours(5) })
Assert-Equal 'StartDelay again: first start kept' (Format-Utc $s.PendingStartUtc) (Format-Utc $t0)
[void](Invoke-TestInbox $s @{ StartDelay = $true } { $t0.AddHours(80) })
Assert-Equal 'StartDelay after the old one ran out: new start' (Format-Utc $s.PendingStartUtc) (Format-Utc $t0.AddHours(80))
$r = Invoke-TestInbox $s @{ Uninstall = $true } { $null }
Assert-Equal 'Uninstall request is passed on' $r.Uninstall $true
Assert-Equal 'Uninstall with no internet: request kept' (Format-Utc $s.PendingStartUtc) (Format-Utc $t0.AddHours(80))
[void](Invoke-TestInbox $s @{ CancelDelay = $true } { $t0 })
Assert-Equal 'CancelDelay clears the request' $s.PendingStartUtc $null
[void](Invoke-TestInbox $s @{ DelayHours = 24 } { $t0 })
Assert-Equal 'DelayHours can not be lowered' $s.DelayHours 48
[void](Invoke-TestInbox $s @{ DelayHours = 500 } { $t0 })
Assert-Equal 'DelayHours raised, capped at 168' $s.DelayHours 168
$d = New-State 0
[void](Invoke-TestInbox $d @{ StartDelay = $true; DelayHours = 72 } { $t0 })
Assert-Equal 'date mode: StartDelay and DelayHours ignored' @($d.PendingStartUtc, $d.DelayHours) @($null, 0)
[void](Invoke-TestInbox $s @{ AddApps = @('explorer', 'Telegram') } { $t0 })
Assert-Equal 'AddApps: system app refused, Telegram added' $s.BlockedApps @('telegram.exe')
[void](Invoke-TestInbox $s @{ AddWords = @('the', 'hot girls') } { $t0 })
Assert-Equal 'AddWords: stop-word refused, phrase added' $s.BlockedWords @('hot girls')
[void](Invoke-TestInbox $s @{ AddApps = @('telegram.exe', 'Discord') } { $t0 })
Assert-Equal 'AddApps: no duplicates' $s.BlockedApps @('telegram.exe', 'discord.exe')

# ---------------------------------------------------------------- block decisions (helper and guard)
function New-BlockState([string]$Level = 'Standard') {
    [pscustomobject]@{ Level = $Level; BlockedApps = [string[]]@('telegram.exe', 'notepad.exe', 'explorer.exe'); BlockedWords = [string[]]@('hot girls')
                       ProtectedUsers = [string[]]@('S-1-5-21-1') }
}
$bs = New-BlockState
$tg = 'C:\Users\me\AppData\Roaming\Telegram Desktop\Telegram.exe'
Assert-Equal 'app: his Telegram is blocked' (Test-AppBlocked 'telegram.exe' $tg 'S-1-5-21-1' $bs) $true
Assert-Equal 'app: name without .exe, any case' (Test-AppBlocked 'Telegram' $tg 's-1-5-21-1' $bs) $true
Assert-Equal 'app: path unknown (elevated) still blocked by name' (Test-AppBlocked 'telegram.exe' $null 'S-1-5-21-1' $bs) $true
Assert-Equal 'app: family member Telegram never closed' (Test-AppBlocked 'telegram.exe' $tg 'S-1-5-21-2' $bs) $false
Assert-Equal 'app: unknown owner never closed' (Test-AppBlocked 'telegram.exe' $tg $null $bs) $false
Assert-Equal 'app: program in the Windows folder never closed' (Test-AppBlocked 'notepad.exe' 'C:\Windows\notepad.exe' 'S-1-5-21-1' $bs) $false
Assert-Equal 'app: critical program never closed' (Test-AppBlocked 'explorer.exe' 'D:\x\explorer.exe' 'S-1-5-21-1' $bs) $false
Assert-Equal 'app: not in the list' (Test-AppBlocked 'discord.exe' 'C:\x\Discord.exe' 'S-1-5-21-1' $bs) $false
$tor = 'C:\Users\me\Desktop\Tor Browser\Browser\firefox.exe'
Assert-Equal 'app: Tor Browser blocked in Strict' (Test-AppBlocked 'firefox.exe' $tor 'S-1-5-21-1' (New-BlockState 'Strict')) $true
Assert-Equal 'app: Tor Browser allowed in Standard' (Test-AppBlocked 'firefox.exe' $tor 'S-1-5-21-1' $bs) $false
Assert-Equal 'app: normal Firefox allowed in Strict' (Test-AppBlocked 'firefox.exe' 'C:\Program Files\Mozilla Firefox\firefox.exe' 'S-1-5-21-1' (New-BlockState 'Strict')) $false

Assert-Equal 'word: Chrome search page' (Get-WordHit 'chrome' 'porn - Google Search' $bs) 'porn'
Assert-Equal 'word: process name with .exe and caps' (Get-WordHit 'Chrome.exe' 'porn - Google Search' $bs) 'porn'
Assert-Equal 'word: own phrase in Edge' (Get-WordHit 'msedge' 'Hot girls - Search' $bs) 'hot girls'
Assert-Equal 'word: not a browser' (Get-WordHit 'notepad' 'porn.txt - Notepad' $bs) $null
Assert-Equal 'word: Sussex in Edge' (Get-WordHit 'msedge' 'Sussex - Search' $bs) $null
Assert-Equal 'word: given word list is used' (Get-WordHit 'firefox' 'cats - Firefox' $bs ([string[]]@('cats'))) 'cats'

# ---------------------------------------------------------------- guard: helper task and backup app closing
$x = [xml](Get-HelperTaskXml 'C:\Program Files\FocusGuard\FocusGuard.ps1' 'S-1-5-21-9')
Assert-Equal 'helper task: runs with no time limit' $x.Task.Settings.ExecutionTimeLimit 'PT0S'
Assert-Equal 'helper task: one copy at a time' $x.Task.Settings.MultipleInstancesPolicy 'IgnoreNew'
Assert-Equal 'helper task: in his session, not elevated' @($x.Task.Principals.Principal.LogonType, $x.Task.Principals.Principal.RunLevel) @('InteractiveToken', 'LeastPrivilege')
Assert-Equal 'helper task: his account in principal and logon trigger' @($x.Task.Principals.Principal.UserId, $x.Task.Triggers.LogonTrigger.UserId) @('S-1-5-21-9', 'S-1-5-21-9')
Assert-Equal 'helper task: restarts every minute' $x.Task.Triggers.TimeTrigger.Repetition.Interval 'PT1M'
Assert-Equal 'helper task: runs the script in Helper mode' ($x.Task.Actions.Exec.Arguments -like '*-File "C:\Program Files\FocusGuard\FocusGuard.ps1" -Mode Helper') $true
Assert-Equal 'helper task: description names the account' ($x.Task.RegistrationInfo.Description -like '*user=S-1-5-21-9') $true
Assert-Equal 'helper task: started through conhost --headless (no window)' @(([string]$x.Task.Actions.Exec.Command -like '*conhost.exe'), ($x.Task.Actions.Exec.Arguments -like '--headless *powershell.exe*-Mode Helper')) @($true, $true)
$g = [xml](Get-TaskXml 'C:\Program Files\FocusGuard\FocusGuard.ps1' 'desc')
Assert-Equal 'guard task: started through conhost --headless (no window)' @(([string]$g.Task.Actions.Exec.Command -like '*conhost.exe'), ($g.Task.Actions.Exec.Arguments -like '--headless *powershell.exe*-Mode Enforce')) @($true, $true)
Assert-Equal 'helper task names' @((Get-HelperTaskName 0), (Get-HelperTaskName 1)) @('FocusGuard Helper', 'FocusGuard Helper 2')

Assert-Equal 'app filter: blocked names' (Get-AppProcessFilter (New-BlockState)) "Name='telegram.exe' OR Name='notepad.exe' OR Name='explorer.exe'"
Assert-Equal 'app filter: Strict adds firefox for Tor Browser' (Get-AppProcessFilter ([pscustomobject]@{ Level = 'Strict'; BlockedApps = [string[]]@(); ProtectedUsers = [string[]]@('S-1-5-21-1') })) "Name='firefox.exe'"
Assert-Equal 'app filter: odd names left out' (Get-AppProcessFilter ([pscustomobject]@{ Level = 'Standard'; BlockedApps = [string[]]@("x' OR Name='y.exe", 'ok.exe'); ProtectedUsers = [string[]]@('S-1-5-21-1') })) "Name='ok.exe'"
Assert-Equal 'app filter: nothing to do' (Get-AppProcessFilter ([pscustomobject]@{ Level = 'Standard'; BlockedApps = [string[]]@(); ProtectedUsers = [string[]]@('S-1-5-21-1') })) $null
Assert-Equal 'app filter: no protected account' (Get-AppProcessFilter ([pscustomobject]@{ Level = 'Standard'; BlockedApps = [string[]]@('ok.exe'); ProtectedUsers = [string[]]@() })) $null

# ---------------------------------------------------------------- panel texts
Assert-Equal 'delay text: on' (Format-DelayText (New-State 48) $t0) 'ON - turning it off takes 48 hours.'
Assert-Equal 'delay text: 7 days' (Format-DelayText (New-State 168) $t0) 'ON - turning it off takes 7 days.'
Assert-Equal 'delay text: waiting' (Format-DelayText $p $t0.AddHours(16).AddMinutes(48)) 'Turn-off requested. 31h 12m left.'
Assert-Equal 'delay text: ready' (Format-DelayText $p $t0.AddHours(49)) 'Ready to turn off. You have 23h to confirm.'
Assert-Equal 'delay text: ran out = back to on' (Format-DelayText $p $t0.AddHours(80)) 'ON - turning it off takes 48 hours.'
Assert-Equal 'delay choices' @($script:DelayChoices | ForEach-Object { Format-DelayChoice $_ }) @('24 hours', '48 hours', '72 hours', '7 days')
Assert-Equal 'delay choice index: current or the next longer one' @((Get-DelayChoiceIndex 48), (Get-DelayChoiceIndex 100), (Get-DelayChoiceIndex 0)) @(1, 3, 1)

# ---------------------------------------------------------------- review fixes
# The four sites FocusGuard asks for the real time can't be blocked (removal would never work).
Assert-Equal 'sites: time-check sites refused' @((Get-SitesFromText 'google.com www.github.com microsoft.com cloudflare.com reddit.com mail.google.com').Valid) @('reddit.com', 'mail.google.com')

# Typed names that exist in the Windows folders are refused (fake Windows folder in the temp dir).
$realSys = $script:SysRoot
$script:SysRoot = Join-Path $script:TestDir 'Windows'
[void](New-Item -ItemType Directory -Force -Path (Join-Path $script:SysRoot 'System32'))
[void](New-Item -ItemType Directory -Force -Path (Join-Path $script:SysRoot 'SystemApps\Fake.App'))
[IO.File]::WriteAllText((Join-Path $script:SysRoot 'System32\fgcalc.exe'), 'x')
[IO.File]::WriteAllText((Join-Path $script:SysRoot 'SystemApps\Fake.App\fgfooui.exe'), 'x')
Assert-Equal 'apps: name found in System32 or SystemApps refused' @((ConvertTo-AppName 'fgcalc'), (ConvertTo-AppName 'FgFooUI.exe'), (ConvertTo-AppName 'telegram')) @($null, $null, 'telegram.exe')
$script:SysRoot = $realSys

# Helper heartbeat: a helper that stopped answering (suspended, hung) is ended by the guard.
$h0 = New-Utc 2027 3 1 12
Assert-Equal 'helper stale: fresh beat' (Test-HelperStale $h0.AddSeconds(-30) $h0.AddHours(-1) $h0) $false
Assert-Equal 'helper stale: old beat' (Test-HelperStale $h0.AddSeconds(-120) $h0.AddHours(-1) $h0) $true
Assert-Equal 'helper stale: never beat, old process' (Test-HelperStale $null $h0.AddHours(-1) $h0) $true
Assert-Equal 'helper stale: just started' (Test-HelperStale $null $h0.AddSeconds(-20) $h0) $false
Assert-Equal 'helper stale: old beat, new process' (Test-HelperStale $h0.AddSeconds(-300) $h0.AddSeconds(-20) $h0) $false
Assert-Equal 'helper report: running' (Format-HelperState $h0.AddSeconds(-10) $h0) 'running'
Assert-Equal 'helper report: stale' (Format-HelperState $h0.AddSeconds(-200) $h0) 'not answering (restarts within 2 minutes)'
Assert-Equal 'helper report: none' (Format-HelperState $null $h0) 'not running (starts again within a minute)'

# ---------------------------------------------------------------- IPv6 DNS that Windows refuses
# Refused-IPv6 record (file based, one line per adapter and IPv6 list).
Assert-Equal 'dns v6: nothing refused before any attempt' (Test-DnsV6Refused 'g1' '2001:db8::1') $false
Add-DnsV6Refused 'g1' '2001:db8::1'
Add-DnsV6Refused 'g1' '2001:db8::1'
Assert-Equal 'dns v6: refusal remembered for that exact list' (Test-DnsV6Refused 'g1' '2001:db8::1') $true
Assert-Equal 'dns v6: a changed IPv6 list is tried again' (Test-DnsV6Refused 'g1' '2001:db8::2') $false
Assert-Equal 'dns v6: another adapter is not affected' (Test-DnsV6Refused 'g2' '2001:db8::1') $false
Assert-Equal 'dns v6: stored only once' (@([IO.File]::ReadAllLines((Get-DnsV6RefusedPath))).Count) 1
Remove-Item -LiteralPath (Get-DnsV6RefusedPath) -Force

# The real Ensure-Dns (defined in Lib mode, before the stub below), with the network cmdlets faked.
# Windows here refuses IPv6 DNS on the adapter, like the ISP case in the bug report.
$script:NetV4 = @('10.0.0.1'); $script:NetV6 = @('2001:db8::1'); $script:SetLog = @(); $script:AcceptV6 = $false
function Get-NetAdapter { [CmdletBinding()] param() [pscustomobject]@{ Name = 'Ethernet'; ifIndex = 7; InterfaceGuid = 'test-guid-1'; Status = 'Up' } }
function Get-DnsClientServerAddress {
    [CmdletBinding()] param($InterfaceIndex)
    @([pscustomobject]@{ AddressFamily = 2; ServerAddresses = $script:NetV4 }, [pscustomobject]@{ AddressFamily = 23; ServerAddresses = $script:NetV6 })
}
function Set-DnsClientServerAddress {
    [CmdletBinding()] param($InterfaceIndex, $ServerAddresses)
    $script:SetLog += ,@($ServerAddresses)
    $v6 = @($ServerAddresses | Where-Object { $_ -like '*:*' })
    if ($v6.Count -gt 0 -and -not $script:AcceptV6) { throw 'tests: IPv6 DNS refused on this adapter' }
    $script:NetV4 = @($ServerAddresses | Where-Object { $_ -notlike '*:*' })
    if ($v6.Count -gt 0) { $script:NetV6 = $v6 }
}
function Get-WantedDns([string]$Level) { return ,$script:DnsStandard }
$script:LogPath = Join-Path $script:TestDir 'dns-log.txt'
$dnsState = [pscustomobject]@{ Level = 'Standard' }
$v4Want = '185.228.168.10,185.228.169.11'
$c1 = Ensure-Dns $dnsState
Assert-Equal 'dns: first run tries IPv6 once, then IPv4 only' @($c1, $script:SetLog.Count, (@($script:NetV4) -join ',')) @($true, 2, $v4Want)
Assert-Equal 'dns: refusal is logged as not filtered' ([bool]((Get-Content -LiteralPath $script:LogPath -Raw) -match 'NOT filtered')) $true
$c2 = Ensure-Dns $dnsState
Assert-Equal 'dns: refused IPv6 is not retried every run' @($c2, $script:SetLog.Count) @($false, 2)
$script:NetV6 = @('2001:db8::2')
$c3 = Ensure-Dns $dnsState
Assert-Equal 'dns: a changed ISP IPv6 list is tried again' @($c3, $script:SetLog.Count) @($true, 4)
$script:AcceptV6 = $true; $script:NetV6 = @('2001:db8::9')
$c4 = Ensure-Dns $dnsState
Assert-Equal 'dns: accepted IPv6 is set in one call and not recorded' @($c4, $script:SetLog.Count, (Test-DnsV6Refused 'test-guid-1' '2001:db8::9')) @($true, 5, $false)
$c5 = Ensure-Dns $dnsState
Assert-Equal 'dns: settled after accepted IPv6' @($c5, $script:SetLog.Count) @($false, 5)

# Whole guard cycle, with everything that changes the PC replaced by stubs.
function Ensure-Files { }
function Ensure-Tasks($State) { }
function Update-Blocklist { }
function Ensure-Hosts($State) { return $false }
function Ensure-Dns($State) { return $false }
function Ensure-Policies { }
function Stop-BlockedApps($State) { }
function Stop-StaleHelpers($State) { }
function Invoke-Lockdown { }
function Remove-RepairTask { }
function Clear-DnsClientCache { }
function Get-NetworkUtc { throw 'tests: no network' }
function Invoke-Uninstall { $script:Removed = $true }
$script:FakePc = $t0
function Get-UtcNow { return $script:FakePc }
function Invoke-TestCycle($State, $PcUtc, $NetUtc, [hashtable]$Request) {
    Get-ChildItem -LiteralPath $script:InboxDir -Filter '*.json' | Remove-Item -Force
    if (Test-Path -LiteralPath $script:ConfigPath) { Remove-Item -LiteralPath $script:ConfigPath -Force }
    Save-State $State
    if ($Request) { Send-Request $Request }
    $script:FakePc = $PcUtc
    $script:Removed = $false
    $net = $NetUtc
    $r = Invoke-EnforceCycle { $net }.GetNewClosure()
    $after = Read-State
    $stat = Read-Status
    return [pscustomobject]@{ Result = $r; Removed = $script:Removed
        Pending = $(if ($after -and $after.PendingStartUtc) { Format-Utc $after.PendingStartUtc } else { '' })
        Message = [string]$stat.Message; Offset = $stat.ClockOffsetSec }
}
$c = Invoke-TestCycle (New-State 48 $t0) $t0.AddHours(50) $null @{ Uninstall = $true }
Assert-Equal 'cycle: ready, no internet: not removed, request kept' @($c.Removed, $c.Pending) @($false, (Format-Utc $t0))
$c = Invoke-TestCycle (New-State 48 $t0) $t0.AddHours(50) $t0.AddHours(50) @{ Uninstall = $true }
Assert-Equal 'cycle: ready + internet: removed' @($c.Result, $c.Removed) @('uninstalled', $true)
$c = Invoke-TestCycle (New-State 48 $t0) $t0.AddHours(60) $t0.AddHours(10) @{ Uninstall = $true }
Assert-Equal 'cycle: PC clock forward, still waiting: refused, kept' @($c.Removed, $c.Pending, $c.Message) @($false, (Format-Utc $t0), 'Still waiting: 38h left.')
$c = Invoke-TestCycle (New-State 48 $t0) $t0.AddHours(80) $t0.AddHours(50) @{ Uninstall = $true }
Assert-Equal 'cycle: PC clock 30h fast, ready by internet: removed' $c.Removed $true
$c = Invoke-TestCycle (New-State 48 $t0) $t0.AddHours(80) $null $null
Assert-Equal 'cycle: PC clock fast, no internet: request kept' $c.Pending (Format-Utc $t0)
$c = Invoke-TestCycle (New-State 48 $t0) $t0.AddHours(80) $t0.AddHours(80) $null
Assert-Equal 'cycle: really ran out: cleared with a note' @($c.Pending, $c.Message) @('', 'The turn-off request ran out.')
$c = Invoke-TestCycle (New-State 48 $t0) $t0.AddHours(20) $t0.AddHours(50) $null
Assert-Equal 'cycle: PC clock slow: offset saved for the panel' $c.Offset 108000
$script:FakePc = $t0.AddHours(20)
Assert-Equal 'panel time: PC clock plus the saved offset' (Format-Utc (Get-PanelNow)) (Format-Utc $t0.AddHours(50))
$c = Invoke-TestCycle (New-State 48 $null) $t0 $null $null
Assert-Equal 'cycle: no request, no internet: ok, nothing removed' @($c.Result, $c.Removed) @('ok', $false)

# ---------------------------------------------------------------- small fixes after review
$std = New-BlockState 'Standard'
$strict = New-BlockState 'Strict'
Assert-Equal 'word: film title not closed in Standard' (Get-WordHit 'chrome' 'Motherless Brooklyn (2019) - IMDb' $std) $null
Assert-Equal 'word: motherless still closed in Strict' (Get-WordHit 'chrome' 'motherless - Google Search' $strict) 'motherless'
Assert-Equal 'word: everyday Strict titles not closed' @(
    (Get-WordHit 'chrome' 'Best paint stripper for wood' $strict),
    (Get-WordHit 'chrome' 'Washing machine hookup kit' $strict),
    (Get-WordHit 'chrome' 'Baby bottle nipple sizes' $strict),
    (Get-WordHit 'chrome' 'Naked Juice smoothie review' $strict)) @($null, $null, $null, $null)
Assert-Equal 'word: DuckDuckGo and Mullvad browsers checked' @((Get-WordHit 'duckduckgo' 'porn at DuckDuckGo' $std), (Get-WordHit 'mullvadbrowser' 'porn - Mullvad' $std)) @('porn', 'porn')
$ds = New-State 48 $null
$r = Invoke-TestInbox $ds @{ ExtendToUtc = '2030-01-01T00:00:00Z' } { $null }
Assert-Equal 'inbox: no hidden end date added to a time-delay lock' (Format-Utc $ds.UnlockUtc) (Format-Utc (New-Utc 2027 1 1))

# ---------------------------------------------------------------- only administrators may leave requests
$script:TrustRequests = $false
$u = New-State 48
[void](Invoke-TestInbox $u @{ StartDelay = $true } { $t0 })
Assert-Equal 'owner: request from a non-administrator is ignored' $u.PendingStartUtc $null
Assert-Equal 'owner: ignored request is still deleted' @((Get-ChildItem -LiteralPath $script:InboxDir -Filter 'request-*.json')).Count 0
$script:TrustRequests = $true
[void](Invoke-TestInbox $u @{ StartDelay = $true } { $t0 })
Assert-Equal 'owner: administrator request is applied' (Format-Utc $u.PendingStartUtc) (Format-Utc $t0)
Assert-Equal 'heartbeat is written to beat\, not the inbox' (Split-Path -Parent (Get-HelperBeatPath 'S-1-5-21-1')) $script:BeatDir

# ---------------------------------------------------------------- scheduled blocking
Assert-Equal 'schedule: valid windows' @((ConvertTo-ScheduleWindow '17:00-19:00'), (ConvertTo-ScheduleWindow ' 22:00-02:00 ')) @('17:00-19:00', '22:00-02:00')
Assert-Equal 'schedule: bad windows refused' @((ConvertTo-ScheduleWindow '25:00-26:00'), (ConvertTo-ScheduleWindow '17:00-17:00'), (ConvertTo-ScheduleWindow '5pm-7pm'), (ConvertTo-ScheduleWindow '17:60-18:00'), (ConvertTo-ScheduleWindow '17:00')) @($null, $null, $null, $null, $null)
$script:FakeLocal = [DateTime]::new(2027, 1, 5, 17, 30, 0)
function Get-LocalNow { return $script:FakeLocal }
$sch = New-State 48
$sch.Schedules = [string[]]@('17:00-19:00')
Assert-Equal 'schedule: sites blocked inside the window (defaults to YouTube)' ((Get-ActiveScheduleSites $sch $script:FakeLocal) -contains 'youtube.com') $true
Assert-Equal 'schedule: not blocked at 19:00 (end is exclusive)' (Get-ActiveScheduleSites $sch ([DateTime]::new(2027, 1, 5, 19, 0, 0))).Count 0
Assert-Equal 'schedule: not blocked before the window' (Get-ActiveScheduleSites $sch ([DateTime]::new(2027, 1, 5, 16, 59, 0))).Count 0
$night = New-State 48
$night.Schedules = [string[]]@('22:00-02:00')
Assert-Equal 'schedule: window across midnight, 23:30 (3 default sites)' (Get-ActiveScheduleSites $night ([DateTime]::new(2027, 1, 5, 23, 30, 0))).Count 3
Assert-Equal 'schedule: window across midnight, 01:00' (Get-ActiveScheduleSites $night ([DateTime]::new(2027, 1, 6, 1, 0, 0))).Count 3
Assert-Equal 'schedule: window across midnight, 03:00 not blocked' (Get-ActiveScheduleSites $night ([DateTime]::new(2027, 1, 6, 3, 0, 0))).Count 0
$sch.ScheduleSites = [string[]]@('youtube.com', 'vimeo.com')
Assert-Equal 'schedule: his own sites are used' (Get-ActiveScheduleSites $sch $script:FakeLocal) @('youtube.com', 'vimeo.com')
$script:FakeLocal = [DateTime]::new(2027, 1, 5, 17, 30, 0)
Assert-Equal 'schedule: hosts state adds the active sites' ((Get-HostsState $sch).ExtraSites -contains 'vimeo.com') $true
Assert-Equal 'schedule: hosts state keeps the lock sites' ((Get-HostsState (New-State 48)).ExtraSites.Count) 0
$script:FakeLocal = [DateTime]::new(2027, 1, 5, 20, 0, 0)
Assert-Equal 'schedule: hosts state drops the sites when the window ends' ((Get-HostsState $sch).ExtraSites.Count) 0
# Inbox: windows and sites are only added, capped, and checked.
$sx = New-State 48
[void](Invoke-TestInbox $sx @{ AddSchedules = @('17:00-19:00', 'bad', '17:00-19:00') } { $null })
Assert-Equal 'schedule inbox: valid window added once, bad ones skipped' @($sx.Schedules) @('17:00-19:00')
[void](Invoke-TestInbox $sx @{ AddScheduleSites = @('youtube.com', 'google.com', 'localhost') } { $null })
Assert-Equal 'schedule inbox: only valid sites (google.com is a time-check site)' @($sx.ScheduleSites) @('youtube.com')
$many = New-State 48
[void](Invoke-TestInbox $many @{ AddSchedules = @(1..12 | ForEach-Object { '{0:00}:00-{0:00}:30' -f $_ }) } { $null })
Assert-Equal 'schedule inbox: at most 10 windows' @($many.Schedules).Count 10
Assert-Equal 'schedule report: shows the window and blocking now' ((Format-Schedule $sch ([DateTime]::new(2027, 1, 5, 17, 30, 0))) -like '*blocking NOW*') $true
Assert-Equal 'schedule report: none when no windows' (Format-Schedule (New-State 48) $script:FakeLocal) 'none'

# ---------------------------------------------------------------- verified in-place update
Assert-Equal 'update: version read from the script text' (Get-ScriptVersion "`$script:Version = '1.2'`r`n") ([version]'1.2')
Assert-Equal 'update: no public key = every update refused (fail closed)' (Test-UpdateSignature ([byte[]]@(1, 2)) ([byte[]]@(3))) $false
$script:UpdateDir = Join-Path $script:TestDir 'update'
[void](New-Item -ItemType Directory -Force -Path $script:UpdateDir)
$script:AppScript = Join-Path $script:TestDir 'app-copy.ps1'
$script:DataScript = Join-Path $script:TestDir 'data-copy.ps1'
Set-Content -LiteralPath $script:AppScript -Value "old" -Encoding ASCII
Set-Content -LiteralPath $script:DataScript -Value "old" -Encoding ASCII
$script:SigOk = $true
function Test-UpdateSignature([byte[]]$Data, [byte[]]$Signature) { return $script:SigOk }
function Put-Update([string]$Version, [string]$Body = '') {
    [IO.File]::WriteAllText((Join-Path $script:UpdateDir 'FocusGuard.ps1'), "`$script:Version = '$Version'`r`n$Body", [Text.Encoding]::ASCII)
    [IO.File]::WriteAllText((Join-Path $script:UpdateDir 'FocusGuard.sig'), 'AAAA', [Text.Encoding]::ASCII)
}
Put-Update '1.2' 'new'
Assert-Equal 'update: signed newer version is applied' (Install-VerifiedUpdate) $true
Assert-Equal 'update: both copies replaced' @((Get-Content -LiteralPath $script:AppScript -Raw).Contains("'1.2'"), (Get-Content -LiteralPath $script:DataScript -Raw).Contains("'1.2'")) @($true, $true)
Assert-Equal 'update: package removed after use' (Test-Path -LiteralPath (Join-Path $script:UpdateDir 'FocusGuard.ps1')) $false
Put-Update '1.1'
Assert-Equal 'update: same version is not applied' (Install-VerifiedUpdate) $false
Put-Update '1.0'
Assert-Equal 'update: older version (rollback) is not applied' (Install-VerifiedUpdate) $false
$script:SigOk = $false
Put-Update '1.3'
Assert-Equal 'update: bad signature is not applied' (Install-VerifiedUpdate) $false
Assert-Equal 'update: bad package removed' (Test-Path -LiteralPath (Join-Path $script:UpdateDir 'FocusGuard.sig')) $false
Assert-Equal 'update: nothing to do = no change' (Install-VerifiedUpdate) $false
$script:SigOk = $true
Remove-Item -LiteralPath $script:AppScript, $script:DataScript -Force

# ---------------------------------------------------------------- TEST BUILD switch (ignored in the release build)
$script:TestBuild = $false
Set-TestBlocking $true
Assert-Equal 'test switch: release build never turns blocking off' @((Test-BlockingOff), (Test-Path -LiteralPath $script:TestOffFlagPath)) @($false, $false)
$script:TestBuild = $true
Set-TestBlocking $true
Assert-Equal 'test switch: test build turns blocking off' (Test-BlockingOff) $true
Set-TestBlocking $false
Assert-Equal 'test switch: test build turns blocking back on' (Test-BlockingOff) $false
$script:TestBuild = $false
$tu = New-State 48
$script:TrustRequests = $true
[void](Invoke-TestInbox $tu @{ TestBlocking = 'off' } { $null })
Assert-Equal 'test switch: release build ignores the request' (Test-Path -LiteralPath $script:TestOffFlagPath) $false
$script:TestBuild = $true
[void](Invoke-TestInbox $tu @{ TestBlocking = 'off' } { $null })
Assert-Equal 'test switch: test build applies the admin request' (Test-BlockingOff) $true
Set-TestBlocking $false
$script:TestBuild = $false

# ---------------------------------------------------------------- result
try { Remove-Item -LiteralPath $script:TestDir -Recurse -Force } catch { }
if ($script:Failed -eq 0) { Write-Host 'ALL PASS'; exit 0 }
Write-Host "$script:Failed FAILED"
exit 1
