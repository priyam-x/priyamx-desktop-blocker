# FocusGuard - handoff for Claude Code

**Owner's big goal (11 Dec 2026):** within one year, a profitable one-person digital product /
service business. Every piece of work should serve that goal. The blocker (Priyamx Blocker,
phone + PC) is the first product; brand: Priyamx (priyamx.com, black/orange). Plan for Play:
`FocusGuardPhone/docs/play-store-plan.md` (free app + Premium subscription).

A Windows 10/11 app that blocks adult websites until a date the user picks, and
refuses to uninstall before then. Built in a claude.ai chat session on 28 Nov 2026,
in a Linux workspace, **so it has never run on Windows yet.** Your first job is to
test it on Windows properly.

On 10 Dec 2026 three features were added, still in Linux only: a **time delay** lock,
**blocked apps** and **blocked words**. See "Time delay, apps and words" below.

## Who you're working with

- Not a developer. Talk casually and directly, give honest, plain advice, and give
  small concrete steps (one thing at a time, exact commands to paste).
- His English is limited. Use very short, very plain sentences and no jargon. If he
  says he doesn't understand, say it again more simply, or give him choices to pick.
- He has **Windows 11 Home**, so there is no Windows Sandbox: test in a VirtualBox VM.
  Setting up the VM was paused at checking his RAM, system type and free disk space.
- It's his own PC, and this is a self-control tool he chose for himself. Keep the
  README's "honest limits" section honest: nothing is unbypassable for an admin.

## SAFETY RULE - read before running anything

**Never press "Start lock" (or run an install) on his real PC while testing.** It
really locks: the files get locked, guard tasks run as SYSTEM, and there is no
override until the date passes. Test only in one of these:

1. **Windows Sandbox** (Windows 10/11 Pro, Enterprise or Education: "Turn Windows
   features on or off" > Windows Sandbox). It's thrown away when closed.
2. A **virtual machine** (Hyper-V, VirtualBox) if he has Windows Home.
3. Only after both pass, a **1-day lock** on the real PC, as the final check.

Read-only checks (parsing, reading code) are fine on the real PC.

## Files

| File | What it is |
|---|---|
| `FocusGuard.ps1` | The whole app: WinForms control panel (default mode), guard cycle (`-Mode Enforce`), helper (`-Mode Helper`), and `-Mode Lib` (defines the functions, runs nothing; for tests) |
| `FocusGuard.bat` | Launcher: asks for admin, starts the panel. A copy is embedded in the .ps1 (`$script:BatContent`) and must stay identical |
| `blocklist.txt` | Bundled list of 76,814 domains (StevenBlack/hosts porn-only, cleaned), used if the download fails |
| `README.txt` | User instructions + honest limits |
| `dev/Check-Syntax.ps1` | Safe check: real PowerShell parser, launcher copy matches, ASCII only, every command exists, then runs `Test-Logic.ps1`. Changes nothing |
| `dev/Test-Logic.ps1` | Logic tests (state merge, delay, apps, words, inbox, block decisions, helper task XML, panel texts, and whole guard cycles with every PC-changing function stubbed). Loads the app with `-Mode Lib`, points all data paths at a temp folder and cuts off the registry and Task Scheduler. Safe on the real PC. On Linux it maps a fake `C:` drive |
| `docs/superpowers/` | Design (spec) and plan for the 10 Dec features. Not in the zip |
| `dev/pscheck.py`, `dev/test_hosts_logic.py` | The checks run in the Linux workspace (optional, need Python) |

## How it works

**Blocking layers** (all applied by the guard cycle, `Invoke-EnforceCycle`):
- **Hosts file**: block list + extra sites (with www./m./mobile.) + DoH/Tor hostnames,
  between `# >>> FocusGuard` / `# <<< FocusGuard` markers, 9 names per line
  (keeps the Windows DNS Client fast). The built block is cached in
  `C:\ProgramData\FocusGuard\hosts-section.txt` and is only rebuilt when its inputs change.
- **DNS**: all "Up" adapters get CleanBrowsing. Standard = Adult filter
  (185.228.168.10 / 185.228.169.11, 2a0d:2a00:1::1 / 2a0d:2a00:2::1). Strict = Family filter
  (185.228.168.168 / 185.228.169.168, 2a0d:2a00:1:: / 2a0d:2a00:2::). If CleanBrowsing
  doesn't answer, it falls back to Cloudflare for Families (1.1.1.3 / 1.0.0.3).
- **Browser policies (HKLM)**: DoH off and SafeSearch forced for Chrome, Edge and Brave,
  plus Brave Tor windows off; DoH off and locked for Firefox.
- **Block list update**: once a day from the StevenBlack porn-only URL (a list with
  fewer than 20k entries is rejected).

**Guard / tamper resistance:**
- Two scheduled tasks run as SYSTEM (`FocusGuard Enforcer` runs the copy in
  `C:\Program Files\FocusGuard`, `FocusGuard Watchdog` runs the copy in
  `C:\ProgramData\FocusGuard`). Each repeats every 2 min, offset by 1 min, plus a
  boot trigger. They're registered through the Schedule.Service COM API with the SDDL
  `D:P(A;;FA;;;SY)(A;;FRFX;;;BA)(A;;FR;;;AU)`, so admins can read and run them but not
  change or delete them. If that SDDL registration fails, it falls back to default
  permissions and logs it.
- A global mutex `Global\FocusGuardEnforcer` stops two guard runs overlapping.
- Each run restores missing tasks and script copies. A copy is only spread if its
  SHA256 matches `ScriptHash` in the registry.
- Lock-down (SYSTEM only, hourly, or straight away if the owner of the app folders or
  hosts file isn't SYSTEM): folders get owner SYSTEM, SYSTEM full control,
  Admins/Users read+execute. `inbox\` gives Administrators modify (requests are accepted only if an administrator or SYSTEM owns the file). `beat\` gives Authenticated Users modify (helper heartbeats only). The hosts file
  is SYSTEM full, others RX. The registry key `HKLM\SOFTWARE\FocusGuard` gets owner
  SYSTEM, Admins/Users ReadKey.

**State and time lock:**
- The lock is stored in 3 places: `config.json`, the registry key, and the guard task
  descriptions (`lock=<UTC>;level=<Level>`). `Read-State` takes the **latest** date,
  the **strictest** level and the **union** of extra sites.
- The panel (elevated, but locked out of the protected files after install) only writes
  `inbox\request-*.json`. The guard applies only changes that make the lock longer or
  stricter (extension capped at now + 366 days).
- Uninstall request: the guard checks the real UTC time from HTTPS `Date` headers
  (google, microsoft, cloudflare, github). It removes everything only if that time is
  after the unlock date, otherwise it writes the reason to `inbox\status.json`, which
  the panel shows.
- If the guard tasks are missing, the panel registers a one-off `FocusGuard Repair`
  SYSTEM task. That runs the same guard cycle, which also handles uninstall requests.

## Time delay, apps and words (added 10 Dec 2026)

Spec: `docs/superpowers/specs/2026-12-10-time-delay-apps-words-design.md`.
Plan: `docs/superpowers/plans/2026-12-10-time-delay-apps-words.md`.

**Lock model.** At "Start lock" he picks a date lock or a time delay.
- `UnlockUtc`: earliest removal time. In delay mode it's 2020-01-01 (surely passed, even with
  a wrong PC clock).
- `DelayHours`: 0 = date mode; 24 / 48 / 72 / 168 = delay mode. Merge = max, capped at
  168. It can only go up.
- `PendingStartUtc`: when a turn-off wait started (internet time), or empty. Removal needs
  internet time >= `UnlockUtc`, and in delay mode a time inside
  [start + delay, start + delay + 24 h] (the confirm window). After that the request
  expires and is cleared. While a request is pending, every guard run checks internet
  time; clearing uses only internet time (no internet: the request is kept). The run saves
  `ClockOffsetSec` (internet minus PC time) in `status.json`; the panel's `Get-PanelNow`
  uses it, so a wrong PC clock doesn't show the wrong button.
- A pending request comes from config and registry only (task descriptions don't carry
  it). If either has none, there is none; otherwise the later start wins. Known gap
  (in the README): an admin who takes over both copies can fake an old request. Making
  the task descriptions vote too was rejected: a failing task registration would then
  block every turn-off.
- Task descriptions are now `lock=<UTC>;level=<Level>;delay=<H>`. The old form still parses.
- New state fields, in config and registry: `DelayHours`, `PendingStartUtc`,
  `BlockedApps`, `BlockedWords`, `ProtectedUsers` (lists are REG_MULTI_SZ, merged as a
  union).

**Whose account.** `ProtectedUsers` holds SIDs (upper case). At "Start lock" the panel
takes the owner of `explorer.exe` in its own session (`Get-SessionUserSid`), not the
elevated token's user. Apps and words are blocked only for those SIDs. Sites, DNS and
browser policies are still machine-wide. (He said family members use their own accounts.)

**Inbox requests (new):** `StartDelay` (needs internet time; ignored if one is already
running), `CancelDelay`, `DelayHours` (raise only), `AddApps`, `AddWords`. The guard
validates them again and writes a reply to `status.json`. In date mode the delay
requests are ignored.

**Helper (`-Mode Helper`).** Runs as him, not elevated, hidden, from the protected copy.
- Task `FocusGuard Helper` (one per SID: `FocusGuard Helper 2`, ...): logon trigger plus
  every 1 min, `IgnoreNew`, no time limit, priority 5, interactive token, least privilege,
  same SDDL as the guard tasks. `Register-HelperTask` tries 4 ways (SID + SDDL, no user +
  SDDL, SID without SDDL, neither) and logs each failure. The guard re-registers it if
  it's missing.
- Mutex `Local\FocusGuardHelper`, tray icon "FocusGuard is on", 500 ms timer.
- Heartbeat: the helper touches `beat\helper-<SID>.txt` every 5 s. Each guard run ends
  helpers with no heartbeat for 90 s (`Stop-StaleHelpers`: suspended or hung), and a new
  helper ignores the mutex when the heartbeat is stale. The report shows running / not
  answering / not running from the heartbeat.
- Words: foreground window -> its process must be in `$script:BrowserProcs` -> title
  cleaned to `" word word "` -> whole-word or phrase match. On a hit: Ctrl+W (SendKeys);
  if the same title is still there after 1 s, WM_CLOSE; then a 1 s cooldown. Helper errors
  go to `%LOCALAPPDATA%\FocusGuard\helper-log.txt` (it can't write log.txt).
- Apps: every 1 s, processes in its own session; `Test-AppBlocked` -> Kill + balloon.
- Started right after install (helper task `.Run`), otherwise within a minute.

**Guard backup.** Each cycle, `Stop-BlockedApps` closes blocked programs owned by a
`ProtectedUsers` SID (CIM `Win32_Process` + `GetOwnerSid`). That catches programs the
helper can't close (run as admin). It never touches another account's programs.

**Safeguards.** `ConvertTo-AppName` and `Test-AppBlocked` refuse anything under the
Windows folder, anything in `$script:CriticalApps`, FocusGuard itself, and typed names
that exist in System32, SysWOW64 or SystemApps. Words: ASCII letters, digits and single
spaces, 3-60 characters, not on `$script:WordStopList`. Built-in lists:
`$script:WordsStandard`, plus `$script:WordsStrictExtra` for Strict.

**Panel.** Client area 560x520. "How to lock" (date or delay), level, tabs Sites / Apps /
Words, and an "Add app..." file picker. Delay-mode button: "Turn off..." ->
"Cancel request" -> "Turn off now".

**Uninstall** also ends the helpers and deletes every `FocusGuard Helper*` task. The
guard tasks are still deleted last.

## Code rules

- Must run on **Windows PowerShell 5.1** (the default on Windows). No PS7-only syntax
  (`?:`, `??`, `&&`, `-Parallel` and so on).
- **ASCII only, CRLF line endings, no BOM** (5.1 reads BOM-less files as ANSI).
- Keep it one .ps1 file. The guard copies and hashes itself.
- Native exes (icacls) go through `Invoke-Native`, because under
  `$ErrorActionPreference='Stop'`, 5.1 turns native stderr into terminating errors.
- Functions that return arrays use `return ,$x`. Callers assign them directly and
  **don't wrap them in `@()`**.
- If you change `FocusGuard.bat`, change `$script:BatContent` to match (Check-Syntax tests this).

## What was checked in the Linux workspace

- A custom static analyzer found no problems: brackets/quotes balanced, every command
  is defined or a built-in cmdlet, every `$script:` variable is assigned, ASCII only.
- The task XML renders well-formed (PT2M interval, StartBoundary offsets).
- A Python port of the hosts logic passed: no rewrite when nothing changed, edits
  restored, user lines kept, a deleted end marker settles in 2 cycles, uninstall
  restores the original file. Site-name cleaning also passed.
- **Not checked**: the real PowerShell parser, and anything touching Windows APIs.
- 10 Dec 2026: PowerShell 7.4 is now installed in the Linux workspace. The real parser
  finds 0 errors, `dev/Test-Logic.ps1` passes, and the helper's C# type
  (`FgUser32`) compiles. Still nothing has run on Windows or touched Windows APIs.

## Changes after handoff (Claude Code, 28 Nov 2026, still Linux only)

- Uninstall now deletes the guard tasks **last** (and the repair task is deleted at the
  end of a run, not mid-run). If Windows stops a task's process when the task is
  deleted, the old order would have left everything in place with no way to uninstall.
- Lock-down also re-runs straight away when a folder or the hosts file inherits normal
  permissions (a re-created folder is owned by SYSTEM, so the owner check missed it and
  it stayed editable for up to an hour).
- IPv6 DNS: an empty list or Windows' `fec0:0:0:ffff::` placeholders count as OK, so
  DNS isn't re-applied (and the DNS cache flushed) every minute on adapters where IPv6
  DNS can't be set. Falling back to IPv4-only is now logged.
- IPv6 refused (fix): when Windows refuses IPv6 DNS on an adapter, the guard falls back to
  IPv4 and records "adapter GUID|IPv6 list" in `DataDir\dns-v6-refused.txt`, so it stops
  retrying every minute. The record expires when that adapter's IPv6 DNS changes. IPv6
  lookups on such an adapter are NOT filtered (logged); fixing that needs a decision (for
  example disabling IPv6 on the adapter), so it is not done here.
- Live StevenBlack porn-only URL checked: reachable, ~76.8k entries.
- Remember: **once a lock starts, a fixed script can't be installed until it ends**
  (`ScriptHash` is locked). That's why the Sandbox tests matter before the real PC.

## Test plan (do in order, one step at a time with him)

1. `git init` and commit everything as a baseline, so any fix can be undone.
2. On his real PC (safe, read-only): run
   `powershell -NoProfile -ExecutionPolicy Bypass -File dev\Check-Syntax.ps1`
   and fix any parse errors. It also runs `dev\Test-Logic.ps1`: every test must pass.
3. In Windows Sandbox or a VM: copy the folder in, run `FocusGuard.bat`, and start a
   1-day lock. Check:
   - The panel report shows the site list count, DNS ON, browsers 10/10, guard 2 of 2.
   - `nslookup pornhub.com` and opening a known adult site are both blocked.
   - Chrome's `chrome://policy` shows DnsOverHttpsMode = off.
   - `schtasks /query /tn "FocusGuard Enforcer" /v` shows it runs as SYSTEM.
4. Tamper tests (elevated PowerShell in the Sandbox). Each should be undone within
   about 1-2 minutes, or be refused:
   - Set the DNS back to automatic.
   - `schtasks /delete /tn "FocusGuard Watchdog" /f` (should be denied).
   - Edit the hosts file (denied).
   - `Remove-Item "C:\Program Files\FocusGuard" -Recurse` (denied).
   - `takeown /f "C:\ProgramData\FocusGuard" /r`, then delete the folder (should be
     restored from the other copy).
5. The panel's Uninstall button while locked must refuse. Also try moving the Windows
   clock forward 2 days and pressing Uninstall: the guard must still refuse (it uses
   internet time).
6. Expiry test: add a dev-only way to set a short lock **in the Sandbox copy only**
   (for example, edit the task descriptions, config and registry to a past date as
   SYSTEM via `psexec -s`). Then check that Uninstall removes everything and puts the
   hosts file, DNS and browser policies back. Don't ship the dev shortcut.
7. New features (in the VM; make a second Windows account first):
   - A blocked app (e.g. Notepad++ or Telegram) closes within ~1 s, and a balloon shows.
     Started "as administrator", the guard closes it within a minute.
   - A blocked word in a Google search closes the tab in Chrome, Edge and Firefox.
     A search for "Sussex" does not.
   - The second account is NOT affected: its apps and searches work.
   - The helper starts at logon. End it in Task Manager: it's back within a minute.
     Note which `Register-HelperTask` way worked (log.txt) and whether a console
     window flashes every minute.
   - Delay mode: start the wait, cancel, start again. Save the VM state, come back after
     the delay, and "Turn off now" removes everything. Moving the clock forward must
     not make it ready.
   - Suspend the helper in Resource Monitor: within 2 minutes it's ended and a new one runs.
   - Restore a saved VM state with the guest clock behind: the panel still shows the right
     button after a guard run (it uses the guard's internet-time offset).
   - Helper CPU and memory over an hour (Task Manager).
8. Check how much CPU each guard run uses (aim for under ~3 s) and look at
   `C:\ProgramData\FocusGuard\log.txt` for repeated errors.
9. Check the panel layout at 125% and 150% display scaling (now 560x520).
10. Only then: a 1-day lock on the real PC, with his OK.

## Risky spots most likely to need fixes

- `RegisterTask(..., sddl)`: does the SDDL apply, and can an admin still `Run()` the
  task? (Start-Enforcer falls back to a repair task if not.)
- `Lock-RegKey` (setting the owner to SYSTEM via .NET), and `icacls /setowner *S-1-5-18`
  as SYSTEM.
- `Set-DnsClientServerAddress` with mixed IPv4 + IPv6 in one call (falls back to IPv4
  only), and whether `Ensure-Dns` keeps re-applying every run because of IPv6 address
  formatting.
- `Resolve-DnsName -QuickTimeout` speed, and `Get-NetworkUtc` behind proxies.
- Antivirus or Defender flagging a SYSTEM task that runs hidden PowerShell and edits
  the hosts file.
- WinForms: event handlers rely on script-scope functions and `$script:ui`.
- Helper task: does `RegisterTaskDefinition` accept a user SID with logon type 3
  (interactive token) plus the SDDL? Which of the 4 fallbacks is used?
- Helper: does `-WindowStyle Hidden` still flash a console (Windows Terminal as the
  default terminal)? Does SendKeys Ctrl+W reach the browser from a hidden process?
- `Get-SessionUserSid`: right account when the panel was elevated with another admin's
  password.
- Word lists: false positives in normal use (the built-in lists are in the settings).

## Known limits (keep them in the README)

An admin can still get around it (Safe Mode, takeown plus registry edits, a USB boot, a
reinstall). It doesn't cover VPN apps, Opera's built-in VPN, Edge Secure Network or
phones. The strongest fix is for him to use a Standard account day to day, with someone
else holding the admin password.

Apps and words: only his own Windows account is covered (not a second account of his).
The helper can be ended in Task Manager (it's back within a minute). Renaming an .exe
gets around app blocking. Word blocking only reads the active tab's title in known
browsers. Programs run as administrator are closed within a minute, not a second.

## Possible next steps (only if he asks)

A signed .exe or a real Windows service, blocking Opera's VPN and Edge Secure Network,
the same protection on his Android phone. (A phone app for his realme P4x was sketched,
option B "Easy setup", but he paused it to do the PC first.)

## Test build switch (added 21 Dec 2026)

- `installer\build.sh test OUTDIR` builds an installer where `$script:TestBuild` is `$true`. The panel then has a **TEST: blocking ON/OFF** button. Off means no hosts block, DNS or browser policy is applied, and the apps and words are not closed. Files, tasks and lock settings stay in place.
- `installer\build.sh release OUTDIR` keeps `$script:TestBuild = $false`. The switch does nothing there, and the button does not exist.
- The switch is for testing only. Never ship the test build. It is visibly marked "TEST BUILD" in the window title and file name.

## Scheduled blocking (added 23 Dec 2026)

- A schedule is one or more windows `HH:MM-HH:MM` in PC local time (may cross midnight), with a list of sites. Default sites: youtube.com, youtu.be, youtube-nocookie.com.
- While a window is open, the schedule's sites are added to the hosts block (`Get-HostsState` feeds `Ensure-Hosts`). Browsers pick it up on the next DNS lookup.
- Panel: the **Schedule** tab. Admin requests: `AddSchedules` (max 10 windows) and `AddScheduleSites`. Windows and sites can only be added until the lock ends, like every other list.
- Known limit: schedule times use the PC clock, not internet time. A user who can change the PC clock can move a window. Standard accounts normally cannot.
- The phone app (FocusGuardPhone) is a separate project. Its schedule is not part of this repo.

## No PowerShell window (fixed 23 Dec 2026)

- Symptom on his PC: an empty "C:\Windows\System32\WindowsPowerShell..." terminal window kept popping up.
- Cause (most likely, not tested on Windows): the scheduled tasks started powershell.exe directly. With Windows Terminal as the default terminal, `-WindowStyle Hidden` is ignored, and the guard runs every minute.
- Fix: tasks now start `conhost.exe --headless powershell.exe ...`. Tasks from older builds are re-registered by the guard on its next run (`Ensure-Tasks` checks for `--headless`).
- Stop-gap for a PC on an old build: Windows Settings > System > For developers > Terminal > "Windows Console Host" (not verified in this session; menu names may differ).

## Verified in-place updates (added 23 Dec 2026, version 1.1)

- The setup of a signed release puts `FocusGuard.ps1` + `FocusGuard.sig` in `ProgramData\FocusGuard\update`. Each guard run calls `Install-VerifiedUpdate`: it checks the RSA-SHA256 signature against `$script:UpdatePublicKey` and requires a newer version. Then it replaces both protected copies, sets `ScriptHash`, and keeps config, registry and lock. A bad or old package is deleted.
- `$script:UpdatePublicKey` is EMPTY in this build, so every update is refused until the owner sets it (fail closed).
- Owner steps: run `dev\make-signing-key.ps1` once (writes `signing\private-key.xml`, never commit or share it), send only the public key text, the developer puts it in `$script:UpdatePublicKey`. For each release: bump `$script:Version`, run `dev\sign-release.ps1`, run `installer\build.sh release OUTDIR`.
- The copy installed from 1.0 cannot update itself in place. Only installs of 1.1 (and later) can take signed updates. Installing 1.1 itself needs the lock to end first (ScriptHash rule).
- Not tested on Windows: the RSA verification (RSACryptoServiceProvider) and the in-place copy. Logic tests use a stub for the signature check.
