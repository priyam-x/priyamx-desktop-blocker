# Time Delay, App Blocking, Word Blocking - Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a "time delay" lock type, per-user app blocking and per-user browser word blocking to FocusGuard for Windows.

**Architecture:** Everything stays in `FocusGuard.ps1`. Pure logic (merging state, delay state machine, name/word cleaning, title matching, block decisions) lives in small functions tested by a new `dev/Test-Logic.ps1`, which dot-sources the script in a new no-op `-Mode Lib`. A new `-Mode Helper` runs in the owner's own session (scheduled task with his SID) and closes blocked apps and tabs; the SYSTEM guard adds app closing as a backup, registers the helper task and handles the new inbox requests.

**Tech Stack:** Windows PowerShell 5.1, WinForms, Task Scheduler COM (`Schedule.Service`), user32 via `Add-Type`, CIM (`Win32_Process`). Tests run with PowerShell 7 here (`~/.dotnet/tools/pwsh`) and with 5.1 on Windows.

**Spec:** `docs/superpowers/specs/2026-12-10-time-delay-apps-words-design.md`

## Global Constraints

- Windows PowerShell 5.1 syntax only (no `?:`, `??`, `&&`, `-Parallel`).
- `FocusGuard.ps1`: ASCII only, CRLF line endings, no BOM. One `.ps1` file for the whole app.
- Native exes through `Invoke-Native`; array-returning functions use `return ,$x` and callers don't wrap them in `@()`.
- `$script:BatContent` must equal `FocusGuard.bat`.
- Delay choices: 24, 48, 72, 168 hours; default 48; cap 168; confirm window 24 hours after the wait ends.
- App and word blocking apply only to SIDs in `ProtectedUsers`; website blocking stays machine-wide.
- Owner's own words: ASCII letters, digits and single spaces only, 3+ characters, not on the stop-list. English-only built-in lists.
- Panel client area about 560x520 or less.
- All user-facing text: short, very plain sentences.
- Commit after each task; keep `dev/pscheck.py`, `dev/test_hosts_logic.py` and `dev/Test-Logic.ps1` passing.

## Review Focus

- Innocent words containing a blocked word ("Sussex", "Essex", "Middlesex", "analysis", "Scunthorpe") must not close a tab -> test in Task 3.
- Internet down when he presses "Turn off now" inside the window: must not remove, must keep the pending request -> test in Task 4.
- PC clock moved forward so the panel shows "Ready" early: the guard must still refuse (internet time) -> test in Task 4.
- A system program typed by name (`explorer`, `powershell`, `cmd`) or picked from `C:\Windows`: refused when added and never closed -> tests in Tasks 3 and 5.
- A family member's copy of a blocked app (another SID): never closed -> test in Task 5.

---

### Task 1: Lib mode and the PowerShell test harness

**Files:**
- Modify: `FocusGuard.ps1` (param block; entry point before `if ($Mode -eq 'Enforce')`)
- Create: `dev/Test-Logic.ps1`
- Modify: `dev/pscheck.py` (known-cmdlet list, as new cmdlets appear in later tasks)

**Interfaces:**
- Produces: `-Mode Lib` (defines all functions and settings, runs nothing). `dev/Test-Logic.ps1` with `Assert-Equal([string]$Name, $Actual, $Expected)` (compares `ConvertTo-Json -Compress` of both, prints `PASS`/`FAIL name`), ends with `ALL PASS` / exit 1.

- [ ] **Step 1:** Write `dev/Test-Logic.ps1`: `. (Join-Path (Split-Path -Parent $PSScriptRoot) 'FocusGuard.ps1') -Mode Lib`, the assert helper, and these first tests ported from `test_hosts_logic.py`: `ConvertTo-SiteName` cases (`'https://www.Reddit.com/r/x?y=1'`->`'reddit.com'`, `'*.example.org'`->`'example.org'`, `'x.com:443'`->`'x.com'`, `'localhost'`->`$null`, `'1.2.3.4'`->`$null`), and `Remove-HostsSection (Build-HostsSection @('a.com'))` -> `''`.
- [ ] **Step 2:** Run `~/.dotnet/tools/pwsh -NoProfile -File dev/Test-Logic.ps1`. Expected: fails (ValidateSet rejects `Lib`).
- [ ] **Step 3:** Add `'Helper', 'Lib'` to the `ValidateSet`; at the entry point add `if ($Mode -eq 'Lib') { return }`.
- [ ] **Step 4:** Run the test. Expected: `ALL PASS`. Also run `python3 dev/pscheck.py FocusGuard.ps1` -> `no problems found`.
- [ ] **Step 5:** Commit `Add Lib mode and PowerShell logic tests`.

### Task 2: Lock model in state (merge, description, save)

**Files:**
- Modify: `FocusGuard.ps1` - `Read-State`, `Save-State`, `Get-TaskDescription`
- Test: `dev/Test-Logic.ps1`

**Interfaces:**
- Produces:
  - State object fields: `UnlockUtc` [DateTime], `Level` [string], `ExtraSites` [string[]], `InstalledUtc`, `DelayHours` [int], `PendingStartUtc` [DateTime or $null], `BlockedApps` [string[]], `BlockedWords` [string[]], `ProtectedUsers` [string[]].
  - `Merge-States([object[]]$Copies)` -> state or `$null`. Each copy: `Unlock, Level, Sites, Apps, Words, Users, Installed, Delay, PendingKnown [bool], Pending`. Rules: latest Unlock; Strict wins; max Delay (cap 168); union of Sites/Apps/Words/Users; earliest Installed; pending = among copies with `PendingKnown`: none if any has `$null`, else the latest.
  - `ConvertFrom-TaskDescription([string]$Desc)` -> copy object or `$null`; accepts `lock=<UTC>;level=<L>` and `lock=<UTC>;level=<L>;delay=<H>`.
  - `Get-TaskDescription($State)` now ends with `;delay=<H>`.
- `Read-State` builds copies (config, registry: `PendingKnown=$true`; task descriptions: `$false`) and returns `Merge-States`. `Save-State` writes the new fields to config.json (`DelayHours` int, `PendingStartUtc` string or `''`, arrays) and the registry (`DelayHours`/`PendingStartUtc` as String, lists as MultiString).

- [ ] **Step 1:** Tests: merge of two copies (dates 1 Jan / 1 Feb -> 1 Feb; Standard+Strict -> Strict; Delay 24+72 -> 72; Delay 500 -> 168; Apps `a.exe`+`b.exe` -> both); pending `(t1, t1)` -> t1, `(t1, $null)` -> `$null`, `(t1, t2>t1)` -> t2; a description copy (`PendingKnown=$false`) never affects pending; `ConvertFrom-TaskDescription` old form -> Delay 0, new form `delay=48` -> 48, garbage -> `$null`; round trip `ConvertFrom-TaskDescription (Get-TaskDescription $s)` keeps Unlock/Level/Delay; a copy with no Apps/Words/Users fields (old config) merges to empty arrays and Delay 0.
- [ ] **Step 2:** Run tests -> FAIL (functions missing).
- [ ] **Step 3:** Implement `Merge-States`, `ConvertFrom-TaskDescription`, update `Get-TaskDescription`, `Read-State`, `Save-State`; `Install-FocusGuard` passes the new fields (defaults: Delay 0, empty lists) so existing behaviour is unchanged.
- [ ] **Step 4:** Run tests -> `ALL PASS`; pscheck clean.
- [ ] **Step 5:** Commit `State: delay, pending request, apps, words, protected users`.

### Task 3: Cleaning and matching (apps, words, titles)

**Files:**
- Modify: `FocusGuard.ps1` - new settings `$script:BrowserProcs`, `$script:CriticalApps`, `$script:WordStopList`, `$script:WordsStandard`, `$script:WordsStrictExtra`; new functions below
- Test: `dev/Test-Logic.ps1`

**Interfaces:**
- Produces:
  - `ConvertTo-AppName([string]$Text)` -> lowercase `name.exe` or `$null`. Takes a bare name or a full path (keeps the file name), adds `.exe` if missing; must match `^[a-z0-9][a-z0-9 ._()+-]{0,100}\.exe$`; `$null` if on `CriticalApps`, if the path is under the Windows folder, if a same-named file exists in `System32`/`SysWOW64`/`SystemApps`, or if it's `focusguard*`.
  - `Get-AppsFromText([string]$Text)` -> `@{ Valid=[string[]]; Invalid=[string[]] }` (one per line).
  - `ConvertTo-BlockWord([string]$Text)` -> lowercase word/phrase or `$null` (rules in Global Constraints).
  - `Get-WordsFromText([string]$Text)` -> `@{ Valid; Invalid }` (split on newlines and commas only).
  - `ConvertTo-TitleKey([string]$Title)` -> `' ' + words joined by single spaces + ' '` (lowercase, every char not `[a-z0-9]` becomes a space).
  - `Find-BlockedWord([string]$Title, [string[]]$Words)` -> first matching word or `$null` (match = key contains `' ' + word + ' '`).
  - `Get-BlockWords($State)` -> built-in list for the level + `BlockedWords`.
- Word lists: Standard = clearly adult terms and adult site names only (include `porn`, `porno`, `pornography`, `xxx`, `nsfw`, `hentai`, `xvideos`, `pornhub`, `xhamster`, `onlyfans`, `nudes`); Strict extra adds broader ones (include `sex`, `sexy`, `nude`, `naked`). English only, ASCII.

- [ ] **Step 1:** Tests: `ConvertTo-AppName`: `'Telegram'`->`'telegram.exe'`; `'C:\Program Files\Telegram Desktop\Telegram.exe'`->`'telegram.exe'`; `'explorer'`, `'powershell.exe'`, `'cmd'`, `'C:\Windows\notepad.exe'`, `'FocusGuard.bat'`, `'..\x'`, `''` -> `$null`. `ConvertTo-BlockWord`: `'  Hot  Girls '`->`'hot girls'`; `'ab'`, `'the'`, `'google'`, `'p*rn'`, a non-ASCII word -> `$null`. `Find-BlockedWord`: `('free PORN videos - Google Search', words)`->`'porn'`; `('porn!!! - Microsoft Edge')`->`'porn'`; `('Sussex weather - Google Search', @('sex'))`, `('Essex')`, `('Middlesex')`, `('analysis of data')` with `@('anal')`, `('Scunthorpe United')` -> `$null`; phrase `'hot girls'` matches `'Hot-Girls 2026 | site'`.
- [ ] **Step 2:** Run -> FAIL.
- [ ] **Step 3:** Implement the settings and functions.
- [ ] **Step 4:** Run -> `ALL PASS`; pscheck clean.
- [ ] **Step 5:** Commit `Cleaning and matching for apps and words`.

### Task 4: Delay state machine, inbox requests, removal rule

**Files:**
- Modify: `FocusGuard.ps1` - `Invoke-Inbox`, `Invoke-EnforceCycle` (uninstall branch), new functions below
- Test: `dev/Test-Logic.ps1`

**Interfaces:**
- Consumes: Task 2 state fields; `ConvertTo-AppName`, `ConvertTo-BlockWord` (Task 3).
- Produces:
  - `Get-DelayStatus($State, [DateTime]$NowUtc)` -> `'None'` (Delay 0 or no pending), `'Waiting'` (now < start+delay), `'Ready'` (start+delay <= now < start+delay+24h), `'Expired'`.
  - `Test-RemovalAllowed($State, [DateTime]$NetUtc)` -> bool: `$NetUtc -ge UnlockUtc` and (Delay 0 or status `'Ready'` at `$NetUtc`).
  - `Invoke-Inbox($State, [scriptblock]$NetTime = { Get-NetworkUtc })` - new request fields: `StartDelay` (needs `& $NetTime`; `$null` -> message "Connect to the internet to start the wait."; ignored if already pending or Delay 0), `CancelDelay`, `DelayHours` (raise only, cap 168), `AddApps`, `AddWords` (validated with Task 3 functions). Returns `Uninstall` and `Messages` as today.
  - `Get-RemovalMessage($State, $NetUtc)` -> plain text for refusals: no internet / "Still locked until <date>." / "Still waiting: 31 h left." / "That request ran out. Ask again to start a new wait."
- `Invoke-EnforceCycle`: clear pending when `Get-DelayStatus` at the PC clock is `'Expired'`; on `Uninstall`, use `Test-RemovalAllowed` with internet time and `Get-RemovalMessage` otherwise. A refused uninstall keeps the pending request.

- [ ] **Step 1:** Tests (fixed times, delay 48): start t0 -> `Waiting` at t0+47h, `Ready` at t0+48h and t0+71h59m, `Expired` at t0+72h; Delay 0 -> `None`. `Test-RemovalAllowed`: date mode before/after date; delay mode Ready -> true, Waiting -> false; delay mode with PC "now" past ready but `$NetUtc` at t0+10h -> false (clock trick). Inbox in a temp `$script:InboxDir`: `StartDelay` with `$NetTime={ $null }` -> no pending + internet message; with fixed time -> pending set; second `StartDelay` keeps the first start; `CancelDelay` -> pending `$null`; `DelayHours=24` when 48 -> stays 48, `=500` -> 168; `AddApps=@('explorer','Telegram')` -> only `telegram.exe` added; `AddWords=@('the','hot girls')` -> only `hot girls`. Uninstall refused with no internet keeps `PendingStartUtc`.
- [ ] **Step 2:** Run -> FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run -> `ALL PASS`; pscheck clean.
- [ ] **Step 5:** Commit `Time delay: state machine, requests and removal rule`.

### Task 5: Block decisions and the helper (`-Mode Helper`)

**Files:**
- Modify: `FocusGuard.ps1` - new functions below; entry point runs `Start-Helper` for `-Mode Helper`
- Test: `dev/Test-Logic.ps1`

**Interfaces:**
- Consumes: Task 3 matching, Task 2 `Read-State`.
- Produces:
  - `Test-AppBlocked([string]$ExeName, [string]$ExePath, [string]$OwnerSid, $State)` -> bool: owner in `ProtectedUsers`; not under the Windows folder; name in `BlockedApps`, or Strict and path contains `\tor browser\`.
  - `Get-WordHit([string]$ProcessName, [string]$Title, $State)` -> word or `$null` (`$null` unless the process is in `$script:BrowserProcs`; uses `Get-BlockWords`).
  - `Start-Helper` (no return): exits if not installed or current SID not in `ProtectedUsers`; mutex `Local\FocusGuardHelper`; `Add-Type` class with `GetForegroundWindow`, `GetWindowText`, `GetWindowTextLength`, `GetWindowThreadProcessId`, `keybd_event`, `PostMessage`; WinForms `ApplicationContext`, `NotifyIcon` (tooltip "FocusGuard is on"), `Timer` 500 ms: every tick the word check (Ctrl+W; after 300 ms the same title still there -> `WM_CLOSE`; 1 s cooldown), every 2nd tick the app check (`[Diagnostics.Process]::GetProcesses()` in this session, `Test-AppBlocked`, `Kill()`, balloon). Re-reads state when `config.json`'s write time changes; keeps the last good state on errors.
- Balloon texts: "FocusGuard closed a page." / "FocusGuard blocked <Name>."

- [ ] **Step 1:** Tests: `Test-AppBlocked('telegram.exe', 'C:\Users\me\AppData\Roaming\Telegram Desktop\Telegram.exe', 'S-1-5-21-1', state with users S-1-5-21-1 and apps telegram.exe)` -> true; same with owner `'S-1-5-21-2'` (family member) -> false; `('notepad.exe', 'C:\Windows\notepad.exe', ...)` with notepad in the list -> false; Tor: `('firefox.exe', 'C:\Users\me\Desktop\Tor Browser\Browser\firefox.exe')` -> true in Strict, false in Standard; normal Firefox path -> false. `Get-WordHit('chrome', 'porn - Google Search', s)` -> `'porn'`; `('notepad', 'porn.txt - Notepad', s)` -> `$null`; `('msedge', 'Sussex - Search', s)` -> `$null`.
- [ ] **Step 2:** Run -> FAIL.
- [ ] **Step 3:** Implement the two decision functions and `Start-Helper`, plus the entry-point branch.
- [ ] **Step 4:** Run tests -> `ALL PASS`; pwsh parser 0 errors; pscheck clean (add `Stop-Process` etc. to its known list if used).
- [ ] **Step 5:** Commit `Helper: close blocked tabs and apps in the owner's session`.

### Task 6: Guard integration (helper task, backup app closing, uninstall)

**Files:**
- Modify: `FocusGuard.ps1` - `Ensure-Tasks`, `Invoke-EnforceCycle`, `Invoke-Uninstall`, new functions below
- Test: `dev/Test-Logic.ps1`

**Interfaces:**
- Consumes: `Test-AppBlocked` (Task 5), state fields (Task 2).
- Produces:
  - `Get-HelperTaskXml([string]$ScriptPath, [string]$UserSid)` -> task XML: `LogonTrigger` with `<UserId>` = SID, `TimeTrigger` repeating `PT1M`, principal `<UserId>` = SID with `<LogonType>InteractiveToken</LogonType>` and `<RunLevel>LeastPrivilege</RunLevel>`, `IgnoreNew`, `<ExecutionTimeLimit>PT0S</ExecutionTimeLimit>`, action `powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "<script>" -Mode Helper`.
  - `Get-HelperTaskName([int]$Index)` -> `'FocusGuard Helper'` for 0, `'FocusGuard Helper 2'` for 1, ...
  - `Ensure-Tasks` also (re)registers one helper task per SID with `RegisterTask(name, xml, 6, <SID>, $null, 3, $script:TaskSddl)` (3 = interactive token), falling back to no SDDL like `Register-GuardTask`.
  - `Stop-BlockedApps($State)`: `Win32_Process` via CIM, only candidates whose name is blocked (or Strict + firefox.exe), owner via `GetOwnerSid`, `Test-AppBlocked`, `Stop-Process -Force`; logs each.
  - `Invoke-Uninstall` also ends running helpers (`Win32_Process` with `-Mode Helper` in the command line) and deletes the helper tasks with the other tasks, last.

- [ ] **Step 1:** Tests: `[xml](Get-HelperTaskXml 'C:\Program Files\FocusGuard\FocusGuard.ps1' 'S-1-5-21-9')` parses; `ExecutionTimeLimit` is `PT0S`; `LogonType` is `InteractiveToken`; both `UserId` nodes are `S-1-5-21-9`; `Arguments` contains `-Mode Helper`; `Get-HelperTaskName 0`/`1` values.
- [ ] **Step 2:** Run -> FAIL.
- [ ] **Step 3:** Implement; add `Invoke-Step 'apps' { Stop-BlockedApps $st }` to the cycle.
- [ ] **Step 4:** Run tests -> `ALL PASS`; parser 0 errors; pscheck clean.
- [ ] **Step 5:** Commit `Guard: helper task, backup app closing, uninstall cleanup`.

### Task 7: Control panel

**Files:**
- Modify: `FocusGuard.ps1` - `Show-Panel`, `Update-Panel`, `Update-UntilLabel`, `Invoke-ApplyClick`, `Invoke-UninstallClick`, `Get-ProtectionReport`, `Install-FocusGuard`; new functions below
- Test: `dev/Test-Logic.ps1`

**Interfaces:**
- Consumes: Tasks 2-6.
- Produces:
  - `Get-SessionUserSid()` -> SID of `explorer.exe`'s owner in this process's session; falls back to the current identity.
  - `Install-FocusGuard([DateTime]$UnlockUtc, [string]$Level, [string[]]$Sites, [int]$DelayHours, [string[]]$Apps, [string[]]$Words, [string]$UserSid)`; delay mode passes `UnlockUtc` = now.
  - `Get-ProtectionReport` adds rows: `Lock type` (date / time delay 48 hours), `Blocked apps` (count), `Blocked words` (`built-in + N of yours`), `Helper` (running / not running, from `Win32_Process` command lines with `-Mode Helper` for his SID).
  - `Format-DelayText($State, [DateTime]$NowUtc)` -> status text: `'ON - turning it off takes 48 hours.'` / `'Turn-off requested. 31h 12m left.'` / `'Ready to turn off. You have 23h to confirm.'`.
- Layout (client about 560x520): status + report at top; "How to lock": (o) Until a date [days] / ( ) Time delay [24 hours, 48 hours, 72 hours, 7 days]; level radios; a `TabControl` with Sites / Apps (list + "Add app..." file picker + text box) / Words (text box, note "Built-in list is always on"); Apply / Start lock; bottom row Refresh, Uninstall-or-"Turn off...", Close. Delay mode locked: the Uninstall button reads "Turn off...", then "Cancel request" while waiting, then "Turn off now" when ready.
- Start-lock confirm text names the lock type, the account ("Apps and words will be blocked for: <name>"), and lists apps and words with "You can't unblock these until the lock ends."

- [ ] **Step 1:** Tests for `Format-DelayText` (delay 48, no pending; pending t0 at t0+16h48m -> `'31h 12m left'`; at t0+49h -> `'You have 23h to confirm'`).
- [ ] **Step 2:** Run -> FAIL.
- [ ] **Step 3:** Implement the functions and the panel changes.
- [ ] **Step 4:** Run tests -> `ALL PASS`; parser 0 errors; pscheck clean; `Check-Syntax.ps1` passes under pwsh except the Windows-only command check.
- [ ] **Step 5:** Commit `Panel: lock type, apps and words tabs, turn-off wait`.

### Task 8: Docs and package

**Files:**
- Modify: `README.txt`, `CLAUDE.md`, `dev/Check-Syntax.ps1` (also run `Test-Logic.ps1`)
- Create: `../FocusGuard-updated.zip` (rebuilt; without `docs/` and `.gitattributes`)

- [ ] **Step 1:** README: plain-English sections for Time delay, Blocked apps, Blocked words; honest-limits additions from the spec. CLAUDE.md: new modes, `ProtectedUsers`, test harness, and the VM test steps from the spec's Testing section.
- [ ] **Step 2:** Run all checks: `pwsh -File dev/Test-Logic.ps1`, `python3 dev/test_hosts_logic.py`, `python3 dev/pscheck.py FocusGuard.ps1`, parser 0 errors, CRLF/ASCII/no-BOM check, launcher-copy check. All pass.
- [ ] **Step 3:** Rebuild the zip; list its contents.
- [ ] **Step 4:** Commit `Docs and package for delay, apps and words`.
