FocusGuard 1.0 - blocks adult sites, apps and words (Windows 10 / 11)
=====================================================================

START
  1. Right-click the zip > Properties > tick "Unblock" > OK.
     (Stops Windows from warning about every file.)
  2. Extract the zip to any folder.
  3. Double-click FocusGuard.bat and press Yes on the admin prompt.
  4. Choose how to lock (see TWO WAYS TO LOCK below) and the level.
  5. Optional: in the Sites, Apps and Words tabs, add what you want blocked.
  6. Press "Start lock" and confirm.
  7. Restart your browsers.

After that, the FocusGuard shortcut on your desktop shows the status. It also
lets you add days, make the wait longer, switch to Strict, or block more
sites, apps and words. You can never make it shorter or weaker.

TWO WAYS TO LOCK
  Until a date   FocusGuard stays on until that date (1-365 days).
                 You can't turn it off before then.

  Time delay     FocusGuard stays on until you ask to turn it off.
                 Then you must wait: 24 hours, 48 hours, 72 hours or 7 days.
                 - Press "Turn off..." to start the wait.
                 - While you wait, you can press "Cancel request".
                 - When the wait is over, press "Turn off now".
                   You have 24 hours to do it. If you don't, FocusGuard stays
                   on, and you must start the wait again.
                 - The wait can be made longer, never shorter.

  Both ways check the real time on the internet. Changing the PC clock
  doesn't help. Starting the wait and turning off need internet.

LEVELS
  Standard  Blocks adult sites. Forces SafeSearch on Google and Bing.
  Strict    Also blocks VPN/proxy sites, mixed sites like Reddit, and sets
            YouTube to Restricted Mode. Blocks more words, and Tor Browser.
            Harder to get around.

BLOCKED APPS
  - Apps tab: type a program's name (for example Telegram), one per line.
    Or press "Add app..." and pick the program's .exe file.
  - If a blocked app opens, FocusGuard closes it in about 1 second and shows
    "FocusGuard blocked ..." near the clock.
  - Windows' own programs can't be blocked, so the PC keeps working.
  - Apps are blocked only in YOUR Windows account (the one that was signed in
    when you pressed "Start lock"). Other people's accounts are not touched.

BLOCKED WORDS
  - If the title of a browser tab has a blocked word, FocusGuard closes that
    tab. Searching for a word puts it in the title, so the search closes too.
    It shows "FocusGuard closed a page." near the clock.
  - A built-in list of adult words is always on. Strict adds more words.
  - Words tab: add your own words, one per line. English letters and numbers
    only, at least 3 letters.
  - Only whole words count: "sex" blocks "sex video" but not "Sussex".
  - Works in Chrome, Edge, Firefox, Brave, Opera, Vivaldi and other common
    browsers.
  - Words are blocked only in YOUR Windows account.

  Apps and words: you can't unblock them until the lock ends.
  The shield icon near the clock ("FocusGuard is on") is the part that
  closes them.

WHAT IT DOES
  - Blocks ~77,000 known adult sites in the Windows hosts file
    (list from StevenBlack/hosts, refreshed daily).
  - Points every network adapter at CleanBrowsing's free DNS filter, which
    also catches new adult sites. If CleanBrowsing stops answering, it
    switches to Cloudflare for Families (also filtered) so your internet
    keeps working.
  - Turns off the "secure DNS" setting in Chrome, Edge, Brave and Firefox
    (that setting would skip the filter) and Brave's Tor windows.
    Chrome/Edge will show "managed by your organization" because of this.
    That's normal.
  - Blocks public DNS-over-HTTPS servers and the Tor Browser download site.
  - Blocks any extra sites you type in (plus their www./m./mobile. versions).
  - Websites are blocked for every Windows account on the PC.

WHY IT'S HARD TO REMOVE
  - Two guard tasks run as SYSTEM, so one of them checks every minute. If you
    change DNS, edit the hosts file, or delete its files or one of the tasks,
    the other puts it back.
  - Its files, settings, tasks and the hosts file are locked so even an admin
    account can't edit or delete them the normal way.
  - The lock is stored in three places. The strongest copy always wins.
  - Turning it off checks the real date on the internet, so changing the PC
    clock doesn't work.

HONEST LIMITS
  If you are the administrator of the PC, no software can be truly impossible
  to remove. A determined person could still get around it with Safe Mode,
  taking ownership of the files, booting from a USB stick, or reinstalling
  Windows. It also can't stop VPN apps, Opera's built-in VPN, or your phone.
  What FocusGuard does is make every way out slow and annoying, so the urge
  passes before you get there.

  Apps and words have more gaps:
  - They are blocked only in your own Windows account. Another account, even
    a second one of yours, is not covered.
  - The part that closes them runs as you, so you can end or pause it (for
    example in Task Manager). It comes back within 1-2 minutes.
  - Renaming a program's .exe file gets around app blocking.
  - Word blocking only reads the title of the tab you are looking at, in
    known browsers. It doesn't read the page itself, or other apps.
  - A program started "as administrator" is closed within a minute, not a
    second.
  - Time delay: an administrator who takes over FocusGuard's settings files
    could fake an old turn-off request. A date lock is harder to fake.
  - Never block google.com, microsoft.com, cloudflare.com or github.com.
    FocusGuard uses them to check the real time, so it refuses them.

  WANT IT REALLY LOCKED? Make a normal (Standard) Windows account for daily
  use, and give the admin password to someone you trust (or write it down and
  seal it in an envelope). A standard account can't change anything
  FocusGuard set up (only pause the part that closes apps and words, for
  a minute or two). The only ways left would be reinstalling Windows or
  booting from a USB stick, which takes real effort.

GOOD TO KNOW
  - Hotel/airport Wi-Fi login pages may not open while the DNS filter is on.
  - Some antivirus programs guard the hosts file and may block FocusGuard.
    If setup reports a problem, allow FocusGuard in the antivirus and run it
    again.
  - Log file: C:\ProgramData\FocusGuard\log.txt

REMOVING IT
  You need internet, so it can check the real date.
  - Until a date: after the date, open the FocusGuard shortcut on the
    desktop > Uninstall.
  - Time delay: open the shortcut > "Turn off..." > wait > "Turn off now".
  It puts DNS, the hosts file and the browser settings back to normal and
  deletes itself.

FILES
  FocusGuard.bat   launcher (asks for admin rights)
  FocusGuard.ps1   the app: control panel + guard + helper
  blocklist.txt    bundled site list, used if the download fails
  dev\             safe checks for testing (they change nothing on the PC)

Block list: StevenBlack/hosts "porn-only" extension, MIT license,
https://github.com/StevenBlack/hosts
DNS filter: CleanBrowsing free filters, https://cleanbrowsing.org/filters
