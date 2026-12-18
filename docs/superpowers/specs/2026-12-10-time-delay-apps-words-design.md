# FocusGuard (Windows) - time delay, app blocking, word blocking

Date: 10 Dec 2026. Status: approved by the owner in plain words (below); builder-checked; his two answers folded in.

## Intent and why

FocusGuard (`FocusGuard.ps1`) is the owner's self-control tool: it blocks adult websites
on his Windows 11 Home PC and makes removing it slow and annoying. He uses (or has seen)
the phone app BlockerHero and asked to "copy BlockerHero but use in PC". We don't copy that
app's name, look or text; we add the same kinds of features to FocusGuard. Out of a list
of BlockerHero-style features he picked three:

1. **Time delay** - turning FocusGuard off makes you wait before it really turns off.
2. **Block apps** - programs he chooses won't open.
3. **Block bad words** - if he searches or opens a page with an adult word, the page closes.

On how the delay fits with today's date lock he picked **"choose each time"**: when starting
FocusGuard, he chooses *lock until a date* (today's behaviour) **or** *time delay*.

He approved this plain version: "1. Time delay: when you want to turn FocusGuard off, you
have to wait, for example 2 days. Only then does it turn off. 2. Block apps: you choose
apps, like Telegram, and they won't open. 3. Block bad words: if you search for a bad word,
the page closes. When you start FocusGuard, you choose: lock until a date or time delay."

Builder-check answers from the owner: **he searches in English only**, and **other people
(family) use this PC with their own Windows accounts.**

He is not a developer and finds technical text hard to follow (he said "I don't
understand" twice). Every screen and message must use short, very plain sentences.

## Goals

- **Two lock types, picked at "Start lock":**
  - *Until a date* - exactly today's behaviour.
  - *Time delay* - no end date. FocusGuard stays on until he asks to turn it off; it then
    waits the chosen delay (24 h, 48 h, 72 h or 7 days; default 48 h) before it can be
    turned off. He can cancel during the wait.
- **Block apps:** he adds programs (pick an .exe, or type a name like `Telegram.exe`).
  A blocked program is closed within about 1 second of starting.
- **Block words:** if the title of the active tab in a known browser contains a blocked
  word, that tab is closed within about 1 second. Search result pages count because the
  search words are in the title. A built-in word list plus his own words.
- **App and word blocking apply only to his Windows account** (the account that pressed
  "Start lock"). Other accounts on the PC are not affected by them. Website blocking stays
  machine-wide, as today.
- Same "only stricter" rule as everything else: apps and words can be added at any time,
  never removed while the lock is on; the delay can be made longer, never shorter.
- Everything keeps working with the existing guard, tamper protection and three-place
  state.

## Non-goals (v1)

- Accountability partner (he didn't pick it).
- Removing single apps, words or sites through the delay. To undo one, he turns
  FocusGuard off (through the delay, or after the date) and sets it up again. *(My call:
  keeps it to one kind of request and one simple screen; mistakes are prevented by the
  safeguards below instead.)*
- Switching lock type after starting. Reading page content or URLs. Blocking inside
  non-browser apps by words. A browser extension. Schedules, streaks, stats.

## Anti-goals

- Blocking something that breaks Windows or FocusGuard itself (see App safeguards).
- Closing innocent pages often (false positives make him switch it off).
- Noticeable CPU, memory or battery use from the helper.
- Antivirus treating FocusGuard as malware (avoid known-flagged tricks).
- Claiming it can't be bypassed. README "honest limits" grows with the new gaps.

## Constraints

- Code rules from `CLAUDE.md` still hold: Windows PowerShell 5.1, ASCII only, CRLF, no
  BOM, one `.ps1`, `Invoke-Native` for exes, `return ,$x`, `$script:BatContent` matches
  `FocusGuard.bat`.
- **The base app has still never run on Windows.** Testing (VirtualBox VM, since he has
  Windows 11 Home) is still required before a real lock, now covering the new features too.
- Word and app blocking must run **inside his Windows session** (SYSTEM in session 0 can't
  see his windows). That process belongs to him, so he can end it in Task Manager; it must
  come back by itself.

## Approaches considered

| Feature | Options | Picked |
|---|---|---|
| Words | (a) helper in his session reads the active browser window's title; (b) browser extension reading page text - on a home PC, Chrome/Edge only force-install extensions from their stores, so it would need publishing; (c) DNS can't see words | **(a)** |
| Apps | (a) helper closes blocked programs within ~1 s, guard (SYSTEM) also closes them every minute as backup; (b) "Image File Execution Options" Debugger registry trick stops launch entirely, but antivirus commonly flags it; (c) AppLocker / Software Restriction Policies - AppLocker isn't on Home, SRP is per-user and weak | **(a)** |
| Delay vs date | owner picked "choose each time" over "only delay" and "date, then delay" | **choose each time** |

## Design

### Lock model (my call)

One model covers both lock types, so the existing "strictest copy wins" merge still works:

- `UnlockUtc` - earliest time removal is allowed (date mode: the chosen date; delay mode:
  the install time, i.e. already passed).
- `DelayHours` - 0 in date mode; 24 / 48 / 72 / 168 in delay mode. Merge = **maximum**.
  Can only be raised (cap 168).
- `PendingStartUtc` - when a turn-off wait started (internet time), or empty.
- Removal is allowed only when internet time >= `UnlockUtc` **and**, if `DelayHours` > 0,
  internet time is between `PendingStartUtc + DelayHours` and that plus **24 hours**
  (the "confirm window"). After the window, the request expires and is cleared.
  *(My call: if the urge has passed by the time the wait ends, nothing happens unless he
  confirms again. Shown to him as "Ready. You have 24 hours to confirm.")*

Stored in all three places: `config.json` and the registry get `DelayHours`,
`PendingStartUtc`, `BlockedApps`, `BlockedWords`; the guard task descriptions become
`lock=<UTC>;level=<Level>;delay=<H>` (Read-State must still accept the old form).
Read-State: latest `UnlockUtc`, max `DelayHours`, union of apps/words/sites; a pending
request counts only if config and registry both have it (if they disagree, the later start
wins; if one has none, none).

### Whose account (from the builder check)

- At "Start lock" the panel records the **signed-in user** of its session: the owner SID of
  `explorer.exe` in the panel's session (not the elevated token's user, which can be a
  different admin account). The confirm dialog says "Apps and words will be blocked for:
  <account name>".
- Stored as `ProtectedUsers` (list of SIDs) in config and registry; merge = union.
- Readiness/expiry: confirming needs internet time inside the window; clearing an expired
  request may use the PC clock (moving the clock forward only expires his own request).
  Raising the delay while a request is pending lengthens that wait.

### Requests (inbox) - additions

- `StartDelay` (delay mode only): guard gets internet time; none -> refuse with "Connect to
  the internet to start the wait." Otherwise save `PendingStartUtc`. Ignored if one is
  already pending.
- `CancelDelay`: clear pending. Always allowed.
- `Uninstall`: date mode as today. Delay mode: allowed only inside the confirm window by
  internet time; otherwise a plain message ("Still waiting: 31 h left." / "That request ran
  out. Ask again to start a new wait.").
- `AddApps`, `AddWords`, `DelayHours` (raise only): like `AddSites`.

### The helper (new `-Mode Helper`)

- Runs as **his** account only, not elevated, hidden, from the protected script copy.
- Scheduled task **FocusGuard Helper**: principal = his user SID (from `ProtectedUsers`),
  interactive token, least privilege (if `ProtectedUsers` ever holds more than one SID, one
  helper task per SID); triggers = at logon + every 1 minute;
  `MultipleInstancesPolicy IgnoreNew`; **no execution time limit** (`PT0S`); same
  protective SDDL as the guard tasks. If he ends it in Task Manager it's back within a
  minute. Avoid a console flash if possible (e.g. `conhost.exe --headless` on Windows 11;
  builder verifies, falls back to `-WindowStyle Hidden`).
- One instance per session (mutex `Local\FocusGuardHelper`).
- A WinForms message loop (no window) with a timer every ~500 ms, user32 calls via
  `Add-Type`, a tray icon ("FocusGuard is on") that shows a short balloon when it blocks
  something ("FocusGuard closed a page." / "FocusGuard blocked Telegram.").
- Re-reads state when `config.json` changes; keeps working with the last good state if it
  can't read it.
- Exits quietly if FocusGuard isn't installed.

### Word blocking

- Every ~500 ms: foreground window -> owning process name. Only these browsers: Chrome,
  Edge, Firefox, Brave, Opera / Opera GX, Vivaldi, Tor Browser, plus any obvious others the
  builder confirms by process name.
- Title -> lowercase, every non-letter/digit becomes a space, padded with spaces; match
  whole words or whole phrases (`" word "`), so "Sussex" doesn't match "sex".
- On a match: send Ctrl+W to that window; if the same title is still there after ~300 ms,
  close the window instead. Cooldown ~1 s so it doesn't close the next tab too.
- **Word lists** (builder curates, ASCII only): *Standard* = clearly adult terms only,
  chosen for very few false positives (examples of the kind: porn, xxx, nsfw, hentai and
  well-known adult site names). *Strict* adds broader terms (e.g. sex, nude). His own words are added on top. Words must be 3+ characters.
  **Owner searches in English only:** built-in lists are English only (no Hindi/Hinglish);
  his own words are limited to ASCII letters, digits and single spaces (the panel refuses
  anything else), so storage and matching stay ASCII-safe. A tiny stop-list refuses words
  that would close almost everything (e.g. the, and, com, www, http, google, search, bing,
  chrome, edge, firefox, new tab).

### App blocking

- Entries are lowercase exe file names (`telegram.exe`). "Add app..." opens a file picker
  for .exe files (stores the file name) or he types a name.
- Helper: every ~1 s list processes, close any blocked one, show the balloon. It can't
  close programs running as administrator; the guard catches those.
- Guard (SYSTEM): every run, close blocked programs **owned by a SID in `ProtectedUsers`**
  (backup); never touch other accounts' programs.
- **Strict** also blocks Tor Browser by path (`\Tor Browser\` in the exe path).
- **Safeguards (my call):** refuse to block anything in the Windows folder or on a
  built-in critical list (at least explorer, svchost, csrss, winlogon, lsass, services,
  smss, wininit, dwm, conhost, powershell, cmd, taskhostw, sihost, ctfmon, RuntimeBroker,
  SearchHost, StartMenuExperienceHost, ShellExperienceHost, TextInputHost, schtasks,
  icacls, MsMpEng, SecurityHealthSystray); refuse FocusGuard's own files. A **typed** name is
  refused if a file of that name exists in `System32`, `SysWOW64` or `SystemApps`; before
  closing a process, skip it if its path is inside the Windows folder. The confirm dialog
  lists exactly what will be blocked, with "You can't unblock these until the lock ends."

### Control panel

- Before starting: "How to lock" - (o) Until a date: [30] days; ( ) Time delay: turning
  it off takes [48 hours v]. Level. Then three short lists (sites / apps / words), e.g. as
  tabs. The window is already too tall for 1366x768 at 125 % (560x596 client area), so
  the layout must shrink: aim for a client area of about 560x520 or less.
- Locked, date mode: as today, plus adding apps and words.
- Locked, delay mode: status "ON - turning it off takes 48 hours". Button "Turn off..."
  -> confirm -> starts the wait. While waiting: "Turn-off requested. 31 h 12 m left."
  [Cancel request]. When ready: "Ready to turn off. You have 23 h to confirm."
  [Turn off now]. Expired: back to normal.
- Report adds: "Blocked apps: 2", "Blocked words: built-in + 3 of yours", "Helper: running".

### Uninstall

Also removes the helper task (last, with the other tasks) and ends running helpers.

### Honest limits (README additions)

Apps and words are blocked only in his own Windows account (another account, including a
second one of his own, isn't covered). The helper can be ended in Task Manager (back within
a minute); renaming a program's .exe
gets around app blocking; word blocking only reads the title of the active tab in known
browsers, not page content or other apps; programs run as administrator are closed within
a minute, not a second.

## Testing

- Extend the Linux Python checks (`dev/`) with ports of the pure logic: title word
  matching (incl. "Sussex" / punctuation cases), app-name cleaning and safeguards, the
  delay state machine (start, cancel, ready window, expiry, clock-change cases), and the
  merge rules. Static check (`pscheck.py`) must still pass.
- In the VM (added to the CLAUDE.md test plan): a second Windows account is NOT affected
  by app/word blocking; helper starts at logon and returns after
  being ended; a blocked app closes; a blocked word in a Google search closes the tab in
  Chrome, Edge and Firefox, and "Sussex" doesn't; delay mode: start wait, cancel, start
  again, save the VM state, resume after the delay, confirm turns it off; moving the clock
  forward doesn't make it ready; CPU and memory of the helper over an hour.

## Left to the builder

Exact word lists and browser process names, UI layout details, how the helper avoids a
console flash, tray icon choice, internal function names, and keeping the code rules.
