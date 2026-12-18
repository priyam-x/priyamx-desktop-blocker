# Start: Priyamx Desktop Blocker (Windows app)

Hi Claude. This is a new chat for my Windows PC app: **Priyamx Desktop Blocker**.
The code is in my GitHub repository `priyam-x/priyamx-desktop-blocker`. Please clone it and read `CLAUDE.md` first. It explains how the app works.

## Who I am and how to talk to me
- I am not a developer. My English is basic.
- Use very short, simple sentences. One step at a time. Give me A/B choices.
- If I say "I don't understand", say it again more simply.
- Use "they/them" for me.

## How we work (my rules)
1. Collect all my ideas first in a list (`docs/ideas.md`). Don't build one small thing at a time.
2. Discuss with me first. Ask me questions. Don't guess what I want.
3. Build only after I say "go".
4. After building: test, review your own work, tell me the mistakes you found and what you learned, and rate yourself out of 10.
5. Don't just agree with me. If you think I'm wrong, tell me why. We are co-workers, not boss and employee.
6. I love organised things. Ask me before you add anything new.

## My goal
Within one year, build a profitable one-person digital product business. Priyamx Blocker (phone + PC) is the first product. Brand: **Priyamx**, colours **black and orange**. Business plan for later (don't build it now): a very low price for young people. I don't want to earn directly from selling the app.

## The app now
- One PowerShell file (`FocusGuard.ps1`) + `FocusGuard.bat` launcher, Windows PowerShell 5.1.
- It blocks adult sites (hosts file, CleanBrowsing DNS, browser policies), blocked apps, and blocked words. It has date lock and time delay locks, and it refuses to uninstall until the lock ends.
- It was **only built in Linux. It has NEVER run on Windows.**
- It still uses the old name "FocusGuard".

## SAFETY RULES (very important)
- **Never press "Start lock" or run an install on my real PC.** A lock is real and hard to undo. Test only in a virtual machine (VirtualBox), or Windows Sandbox. I have Windows 11 Home, so there's no Sandbox: use a VM.
- Read-only checks on my real PC are fine (`dev/Check-Syntax.ps1`, `dev/Test-Logic.ps1` are safe).
- My PC: DESKTOP-H6RQLR5, 12 CPU cores, about 7 GB RAM, about 100 GB free.
- On my computer, **always ask me before every action**: tell me what you'll do, which file or folder, and if it's safe or risky. I say yes or no.
- Never save keys, passwords or `.env` files to GitHub. The repository is public. If you're not sure if something is secret, ask me.
- My PC Desktop is inside OneDrive. My private keys are in `C:\Priyamx-Private`. Never put them in OneDrive or GitHub.

## Match the phone app (Priyamx Blocker for Android, version 2.3)
The phone app is in `priyam-x/free-uninstall-protection-porn-blocker-app-for-android`. Things there that the PC app may need too (discuss with me first):
- Name "Priyamx Blocker" and the logo: two-tone orange shield with a black serif "PX".
- Lock times: only 24 hours, 30, 90 or 365 days. No early exit. It ends by itself, then asks "Renew?".
- Deleting something from the blocklist during a lock waits 24 hours.
- Friend PIN, and an unlock code from support (`priyam.official.org@gmail.com`).
- A Feedback button (email).
- A temporary Reset button for testing. It must be removed before the public release.

## First steps
1. Read `CLAUDE.md` and `docs/`.
2. Ask me: first **test** the old app safely in a VM, or first **update** it to match the phone app? (My last helper suggested: test first.)
3. Help me set up VirtualBox step by step if we test.
