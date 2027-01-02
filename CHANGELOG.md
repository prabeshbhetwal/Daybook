# Changelog

All notable user-facing changes to Daybook are documented here.
This file drives both GitHub Release notes and in-app update descriptions.

## [1.21.0] - 2027-01-03

### What's New
- After each update, Daybook shows what changed, with every earlier version underneath. Open it again from Settings › About & Updates or the Help menu.

### Agents while you are away
- Everything your coding agents did while you were away is now one **Agent session** on the timeline, with a row for each agent. It never counts toward your focus time or goals.
- Work that runs in T3 Code shows the agent doing it: Claude Code, Codex or Antigravity.
- Agent time stays complete when T3 Code is busy and slow to answer.
- **Your day so far** says how long your agents worked, and how much of that was while you were away.
- If a session ended because you were away too long, Daybook asks what you were doing when you return. Choose Later and the question waits on that day.

### Your calendar at work
- A meeting held while you were away is the first answer offered. One tap records it.
- When a meeting begins, start its session in one tap from Focus or the menu bar.
- **Today's goals** shows what is left and how much free time your meetings leave.
- **Day Review** shows tomorrow's meetings and your longest clear stretch.
- **Time of day** outlines the meetings still to come.

### Breaks and Pomodoro
- The break menu offers the lengths that end before your next meeting, and break reminders wait until a meeting is over.
- Pomodoro says how many rounds fit before your next meeting.
- **Park** stands out in the last five minutes before a meeting.

### Calendar privacy
- A meeting's name and time are saved only when you choose to record it. Nothing else from your calendar is kept.
- Calendars you turned off stay off when a sync brings them back.

## [1.20.2] - 2027-01-01

### History
- History opens faster on long timelines. Returning from a day reuses the calendar, and a running session updates just the current month.
- Search results and app filters appear sooner. Use the arrow keys on the daily chart to choose a day, then press Return to jump to it.
- Moving between results keeps your place. If an edit removes a matching session, History no longer scrolls back to it.
- You can browse while period summaries load. The current month’s pace updates when you return, even if you left Daybook idle.

### Coding agents and sessions
- Daybook keeps tracking connected T3 Code runs while your Mac is awake with the screen locked or off. Today and Agent History show that work without adding it to your focus or goals.
- Agent History shows simultaneous T3 Code projects and counts their overlapping time once in the overall total.
- Session split receipts appear at the cut. When a session is split again, undo the later split first to restore each piece safely.

## [1.20.1] - 2026-12-31

### Today and coding agents
- Consecutive Claude Code runs that finish outside a focus session now share one **Coding** card. Expand it to see each run. Requests that need your attention stay visible.
- Battery and plugged-in details stay on the right of the card. Gaps on the timeline now explain when Daybook has no record of Mac activity, even if an agent was working.
- If an agent disconnects, Daybook keeps the work it saw and marks the end time as uncertain. Old approval requests clear even when app recording is off.

### Sessions and time away
- Automatic pauses keep their original end time through a restart. Daybook also keeps track of when you stepped away if you restart while the Mac is locked.
- Your task, category and timer stay visible in narrow windows and at larger text sizes. Less frequent actions move into **More**.
- Each Away choice explains how it affects your time and task. If Daybook cannot save your answer, you can retry without typing it again.

### History, backups and sync
- Daybook preserves notes when a history file is missing, checks the contents of backups before removing older copies and stops an incomplete sync from replacing a good export.
- Interrupted sync decisions can be retried. Undoing **Keep Both** brings back your previous choices.
- History shows when it uses today’s goals to compare days. Open an individual day to see how you did against the goals you had then.
- Ask Daybook distinguishes apps with similar names, such as Code and Xcode, and asks you to choose when a name could mean more than one app.

## [1.20.0] - 2026-12-29

### Park work
- **Park** ends the running session and keeps your place. Add a few words about where you were, or press Esc to leave it as it is.
- Parked work waits on Focus and in the menu bar with a Resume button. You can also record a shortcut in Settings › Keyboard to park from any app.

### Finish line
- Set the time your workday ends in Settings › Sessions & Goals. A small flag marks it on the day strip, and **Finish Day** ends the day sooner.
- Once you cross it and are free, one calm card shows the time you focused and opens Day Review. New nudges then stay quiet until tomorrow, while recording and any session you start carry on.
- Write **First thing tomorrow** in Day Review and it is waiting for you the next morning.

### Before your next meeting
- Turn on **Use my calendar** in Settings › Sessions & Goals to see the time left before your next meeting, and one piece of open work when one usually fits.
- Event names and times stay in memory and are never saved. You choose which calendars count.

### Agents that need you
- When a coding agent waits for you, an Open button brings its app forward. Agents running in tmux, over SSH or in the background may not have one.
- Record a shortcut in Settings › Keyboard to go to the agent that has waited longest.
- The Codex connection no longer ends with an error when Codex closes first.

## [1.19.0] - 2026-12-29

### Today and Day Review
- See when you focused, took a break or worked with an agent in the strip beside the date. Select a segment to open it on the timeline.
- Day Review compares the day with your usual pattern and brings completed work, notes and unfinished business together. Completed next steps stay in view when you add another.
- Use the pencil to move cards in place. Goal details show what each session contributed, and app details show when you used each app.

### History and agents
- Switch between Timeline, Projects and Agents within History. Open a project to see its work over time, or use Agents to see when you and your tools worked together and when they waited for you.
- Moving across the History calendar highlights each day without refreshing the whole calendar. The legend stays clear at larger zoom levels.
- The Today timeline marks time you worked together and shows work an agent did on its own.

### Awards and goals
- Your focus hours fill a path towards the next milestone. Each earned medal keeps its date and shows the work behind it. You can copy the medal as an image.
- New medals appear at a pause, after any call has ended. Turn celebrations off in Settings if you prefer.
- Changing a session's category updates the goal for the day it was recorded on, including days that have closed.

## [1.18.0] - 2026-12-28

### Your time is counted correctly
- Being away twice before you answer no longer erases work you had finished, and work done after an unanswered question is counted in its own session.
- Answering an old away question keeps the work on the day it was done.
- Changing the Mac’s clock no longer changes your focus time.
- App limits count apps they used to miss, and films and videos you watch without touching the Mac. Recent days are corrected once.
- Turning a category off for focus applies from that day. Earlier days keep their totals.
- A goal you add today no longer appears on past days, and renaming a category keeps the apps that fill its goal.

### Time away, breaks and automatic sessions
- **Later** and Esc put the full-screen away question off. It waits in the menu bar and on Today, and your app gets the keyboard back after you answer.
- A stray Return or Space no longer answers the away question. **Show Question** on Today brings it back when you are ready.
- A quick look at a work app no longer starts a session. Daybook waits for about five minutes of work, then counts from when it began, leaves out trips to email and other apps, and ends the session where the work did.
- After Stop or Undo, nothing starts by itself until you have been away from your work apps for ten minutes.
- Break reminders, Pomodoro cards, automatic Pomodoro breaks and praise wait until your call ends, and taking your breaks no longer brings many more reminders.
- You can put off or skip a break from the menu or the keyboard, even after its card has gone.
- A Pomodoro round is completed only if you were there at its end.

### Ask Daybook
- Ask looks figures up again for every question and shows only figures it has just looked up.
- Ask understands periods such as last Tuesday, the last 7 days, the week before last and this weekend.
- Ask knows your projects by name, and can say which sessions took most of your time.

### Agents
- Claude Code sessions you resume are followed again, and long steps an agent works through in silence are counted in full. Stopping Claude Code with Esc ends its working time straight away.
- Agent History adds last week, the last 90 days, your time beside your agents’ time, and time by project.
- Daybook no longer stores folder paths or session IDs from coding tools, and tidies the ones it had.

### Privacy, backups and sync
- A session you remove is erased, with its note, after 7 days. Until then you can undo it.
- With **Record app use** off, sessions no longer save which app was in front.
- Settings, Ask and the welcome tour name everything that can leave your Mac. The site signal says that private windows are not excluded.
- Sync between your Macs carries a long history, keeps your own categories, and no longer brings back a session you removed.
- If a file is damaged, Daybook keeps everything that can still be read, and Settings can bring back more.
- Backup clean-up keeps your last full backup and leaves your other Macs’ backups alone.

### Search and speed
- Searching, Awards and Insights stay quick with years of history, even while a session runs.
- Search understands “October and November”, “since March”, “1 to 5 October”, “Q3” and “9am”, and finds sessions named after a month or another filter word.
- You can remove a session from a past day in History. The question says how much time goes and on which days.

### Polish and accessibility
- Every row on the timeline lines up, and the toolbar, sidebar and timeline use the same words for what a session is doing.
- A half-typed name or next step stays when the card closes, the session ends or you change page.
- VoiceOver speaks durations in words and can press History rows. Increase Contrast and Differentiate Without Colour are honoured.
- The session controls fit a small screen at the largest zoom.
- In dark mode, sessions stand out from breaks, gaps and other app use.

### Before you download
- Daybook needs a Mac with Apple silicon and macOS 14 or later.

## [1.17.0] - 2026-12-27

### Insights
- See your work patterns as charts: focus by day and by category, your hours, a map of your week, the length of your focus stretches and how often you pause. Point at a bar for its figure, or choose the circled i for how it was worked out.
- Compare the five days before an experiment with the five days during it, side by side.

### Today
- Pick up a card in the side panel and put it where you want it. The other cards move aside to show where it will land, and any place works, including one step down and last.
- **Review Today** is now beside the date. **Today’s briefing** is at the top of the side panel, with yesterday’s recap and your best focus hours.
- Every card in the side panel now has its own surface.
- A break you rename keeps its row, its length and its menu, and offers Undo there.
- **Expand All** opens every card that can open and leaves the measurement notes closed. A folded run of quiet stretches shows when it began.

### Projects
- What you type in Projects is still there when you close and reopen it.
- A project opens on its totals, work, notes and accomplishments. Add sessions from the newest few, or search for one.

### Fixes
- **Open Daybook** in the menu bar leaves an open sheet as it was.
- The calendar no longer says nothing was recorded on a day with logged focus.
- The longest stretch award ignores damaged records, and a report no longer calls uncounted time focused.
- Withdrawing your team summary keeps everyone else’s on screen.

## [1.16.0] - 2026-12-27

### Today
- Open straight to your timeline. The toolbar keeps one live session clock and shows Pomodoro progress. Click the Pomodoro indicator to see the countdown.
- See daily focus progress in one ring. Open the calculation to see how Daybook counted the time.

### Review and Insights
- Open **Review Today** at the end of the timeline. It compares your logged focus with the same local time on earlier days.
- Daybook only suggests names for completed focus stretches of at least ten minutes. The hourly bars in Insights share a baseline.
- Open **Projects** and **Agent History** from History. Find **Sync and Sharing** under **Settings > Privacy & Data**.

### Recovery and backups
- Daybook preserves pending work and recorded power readings when history is temporarily unreadable, and explains when focus progress cannot be verified.
- Automatic backups keep the newest usable copy around daylight-saving changes. Backup errors report why the destination could not be used.
- Interrupted OpenCode updates can recover. Clearing Agent History gives you a way to retry if some entries could not be removed.

## [1.15.1] - 2026-12-20

### Automatic focus
- Keep your activity rules and let Daybook start sessions in other work apps. Turn on **Guess sessions in apps without rules** in Automation. Apps in disabled rules stay excluded.
- Turning off activity rules restores your previous guessing preference. Daybook also respects manual pauses when you switch apps.

### Today and History
- See recorded app use and time outside sessions alongside your focus total, even after a short session starts.
- Today explains when your current rules leave a work app out. Open a recorded stretch to log it as focus.
- Expand a session to see which rule named it and how your time was split across app categories.

## [1.15.0] - 2026-12-20

### Today and History
- See logged focus beside the time that counted towards your goal. Open **How this was counted** to trace the difference back to individual sessions.
- Read a daily briefing without Apple Intelligence. Save your next step, continue a recent session or start again, and use **Review Today** to correct the day and plan tomorrow.
- Group related sessions into projects. Explore work patterns, try a five-working-day experiment and see how the evidence behind a suggested break or focus length was calculated.
- Track two new milestones and see the last two weeks together in Awards.

### Agent work
- Connect T3 Code in **Settings › AI & Agents** so Daybook can recognise a running agent on this Mac during focus. The menu-bar timer shows your time and Agent time separately. Away prompts still cover time after active work ends.
- See recorded activity, overlap with your work and confirmed waits in Agent History. Open requests stay separate from completed waits.
- Choose whether a declared hand-off can continue through a screen lock up to a finite limit. Sleep ends the hand-off.

### Data and sharing
- Check data health, preview a backup, recover an intact copy to an empty folder or create a portable export. Recovery leaves current history in place.
- Manually exchange completed sessions between Macs through a private cloud folder. Preview changes before importing and include notes only if you choose.
- Share daily totals through a separate team folder. Anyone with access to a chosen folder can read its files. Withdrawing a summary cannot recall copies others have already saved.

## [1.14.1] - 2026-12-18

### Today
- See when your Mac switched between battery and mains power. Changes first detected after sleep are labelled so you can tell when Daybook observed them.
- Hover over an app or a coloured activity bar to see the timing immediately. Longer lists of quick glances expand to show every app.
- Change an app’s category and see the updated timing in Today, History, goals and reports.

### History
- Open months and weeks faster, then select a day to see its full timeline and focus totals. Choose **Write a Note** when you want a weekly or monthly summary.
- Search includes sessions that don’t count towards focus, and app details use the day you’re viewing.

### Settings and session controls
- Keep Settings sections one click away with a compact icon sidebar.
- Use Pomodoro, History and Settings more comfortably in a narrow window.
- Suggested session titles respect your edits and stay consistent across reports and Ask Daybook.

## [1.14.0] - 2026-12-18

### Added
- **Inline activity pinning:** Pin or unpin any recent or pinned activity with a single click straight inside the activity chooser—no separate pinning form required—pin newly typed activity names inline, and undo accidental unpins immediately.

### Changed
- **App-wide interactive polish:** Tightened keyboard navigation, Escape and focus behaviour, hover and press feedback, disabled-state clarity, hit-target sizing, contrast, dynamic shortcut tooltips, confirmation prompts on destructive actions, and copy/scroll ergonomics across Focus, the menu-bar popover, Today, History, Calendar, Awards, Settings, Ask Daybook, Away prompts, and onboarding.
- **Clearer navigation and controls:** Added a Clear Search button in Settings, improved the Calendar **Today** jump when viewing another month, supported numeric keypad Enter alongside Return and Space when answering Away prompts, and preserved your new-session activity draft if starting is blocked by a pending away question.

### Fixed
- **Instant General settings:** Cached login-item status across redraws so opening **Settings › General** no longer pauses while checking system login-item state.
- **Settings search for Ask Daybook:** Searching Settings for Apple Intelligence still routes to **Settings › AI & Agents** for Ask Daybook even when Apple Intelligence is turned off, while keeping the unavailable on-device toggle hidden.

## [1.13.0] - 2026-12-16

### Added
- **OLED appearance mode:** Added a true pitch-black **OLED** theme option in **Settings › Appearance** with high-contrast glyphs, chromatic category colour pickers, monotonic Mac-activity bars and matching OLED window, popover and sheet backdrops.
- **Refreshed App Icon & Settings icons:** Updated Light and Dark Daybook app icons (including macOS 26 Liquid Glass support) alongside refreshed monochrome sidebar icons across Settings.
- **Outside-session categorisation & logging in Story:** Change any app's category directly inside an expanded **App use outside a session** block, log outside-session stretches straight into a focus session (with Undo), and control how short pauses group loose app use via **Settings › Story & History**.
- **Smarter automatic session controls:** Customise **Start automatic session after** dwell time and toggle **Count reading & AI tools with light typing** in **Settings › Sessions & Goals** so reading docs or waiting on an AI tool stays counted accurately.
- **Help menu links & custom backup bookmarks:** Added **Privacy Policy** and **Support** links in the Help menu and Settings, plus reliable security-scoped access for custom backup folders across relaunches.

### Changed
- **Clearer Story pause anatomy:** Idle gaps that include lock or display-sleep events can now expand in Story to show what happened during the pause.
- **Reliable local AI agent event listener:** Switched the local agent event receiver to non-blocking event-driven I/O so alerts arrive cleanly even under heavy system load.

### Fixed
- **Break countdown accuracy:** Stopped showing a phantom **Look away** countdown when a deeper Pomodoro or main break will silence it before it comes due, rounded popover break countdowns up consistently to match active timers, and advanced break status cleanly after Eyes prompts and clock changes.
- **Pomodoro & away reliability:** Prevented automatic Pomodoro breaks from firing behind a locked screen, sleeping display or Agent Hand-Off; fixed away-decision resolution from Pomodoro overtime, queued second-absence Undo, stale-pause expiry under standalone continuation, and atomic Pomodoro history deletes.
- **Sessions, presence & Step Away:** Fixed double-subtraction and spurious away prompts when stopping or breaking from a paused state, hardened post-wake presence confirmation against pre-sleep input and synthetic counters, ensured every exit path from **Step Away** resumes tracking, and preserved Undo after renaming or recategorising away-credited stretches.
- **History, goals, awards & Ask Daybook:** Preserved stored session activity when deleting custom App Categories, fixed westward time-zone beat lookups and cross-midnight search clipping, updated goal and award caches immediately on taxonomy edits, and fixed Ask Daybook app ranking, Settings Undo, custom working hours, and quoted search filters.
- **Keyboard shortcuts, Settings & zoom polish:** Stopped shortcut recorders cleanly on click-outside or focus loss, routed `Cmd+F` cleanly between Settings and History, fixed Escape handling in Session Reports, auto-expanded collapsed Settings panels from Smart Search, added confirmation before clearing agent history, and made floating editors scroll cleanly at up to 160% zoom.

## [1.12.0] - 2026-12-13

### Added
- **Visual Appearance settings:** Choose **System**, **Light** or **Dark** using interactive mini-window preview cards alongside visual **Comfortable** and **Compact** density cards, an updated **Zoom** slider and a live preview row in **Settings › Appearance**.

### Changed
- **Permissions preserved across future updates:** Release builds are now signed with a persistent code-signing identity and verified before shipping, so after one final re-approval when updating from an older build, macOS keeps **Input Monitoring** (MX Master 4 haptics) and **Accessibility** grants intact across every future in-app update.
- **Industry-standard Settings sidebar:** Moved **Appearance** directly under **General** in the **App** section, grouped **Permissions** beside **Privacy & Data** under **Daybook**, removed the stranded Presentation group and made the sidebar automatically scroll deep-linked bottom sections into view.
- **Calmer native controls and clearer typography:** Un-stretched Settings dropdown menus and segmented controls so short options hug their labels cleanly, removed the harsh blue tint wash from buttons and segmented pickers, kept button sizes steady at every zoom level, removed duplicate permission buttons and refined section heading, row label and supporting text sizes.
- **Cleaner App Categories page:** Replaced boxy category tiles with wrapping capsule pills, left-aligned the view filter with the search bar and capped suggestions with **Show more** and **Dismiss All** controls.

### Fixed
- **Irrelevant App Category suggestions:** Ambiguous browsers and generalist overrides (such as Research or Utility) no longer flood **Settings › App Categories** with unrelated suggestions, and dismissed suggestions stay dismissed across relaunches.

## [1.11.1] - 2026-12-12

### Fixed
- **Side-by-side Pomodoro timers in the menu bar:** Choosing **Pomodoro · Session** or **Session · Pomodoro** now shows both timers together with the separator instead of dropping the second timer.
- **Menu bar timer icon and steady digits:** The **Goal ring + timer** icon style now displays its timer mark beside the Pomodoro countdown in every layout, with fixed-width digits that stay still as seconds tick and proper dimming when paused.

## [1.11.0] - 2026-12-12

### Added
- **Custom App Categories:** Create, edit and delete your own App Categories with a custom name, icon, colour and assigned apps in **Settings › App Categories**, and choose whether each category counts towards Focus Score (for daily goals) or carries a daily limit.
- **Customisable window shortcuts:** Click any in-app command in **Settings › Keyboard** to record a new key combination, clear it or reset it to default, with conflict and macOS reserved-shortcut checks.
- **What's New in Settings:** Open release notes for your installed version straight from **Settings › About & Updates**.
- **Copy Diagnostics:** Copy version, macOS details and local recovery status from the collapsed **Troubleshooting & local diagnostics** section in one click.
- **Awards discoverability:** View **Awards** from Today's goals even before a streak starts.

### Changed
- **Session Categories and App Categories:** Renamed **Categories** to **Session Categories** across Settings so session filing and per-app categories stay clearly distinct, tucked custom system icon entry into a collapsed disclosure, and cleaned up Add Goal hints.
- **Polished Keyboard Settings:** Organised shortcuts into **Global shortcut** and grouped **Window shortcuts** (**Session**, **Pomodoro**, **Navigation** and **View**) with macOS keycap chips and Pomodoro shortcuts listed alongside session controls.
- **Cleaner Pomodoro controls and copy:** Matched the active Pomodoro card in the menu-bar popover to the focus timer layout with balanced action buttons, tightened popover and Settings dropdown labels so nothing truncates, and hid the Agent Hand-Off Pomodoro option when Agent Hand-Off is off.
- **Cleaner Settings organisation:** Merged **Updates** and **About** into **About & Updates**, and folded the experimental **Hand off to agent** switch into **AI & Agents**.
- **Progressive disclosure in Settings:** Folded **Weekday plan**, **Overrides** and **Diagnostics** behind calm summary disclosures, tucked legacy agent setup under **Manual setup & other tools**, and hid inactive break reminder cards and automatic backup retention rows when turned off.
- **Clearer everyday wording:** Removed internal filenames, bundle identifiers, raw folder paths, transport labels and permanently disabled browser-signal switches on unsupported macOS versions.
- **Accurate tour and Ask links:** Updated onboarding tour cards, Ask Daybook guides and Settings pointers to match the current Settings layout.

### Fixed
- **Backups while AI coding tool hooks are running:** Automatic and manual backups now skip live local socket files before copying instead of failing mid-backup.
- **Active Pomodoro popover clipping:** Fixed the duplicate `+ +5m` label and stopped active Pomodoro action buttons from pushing popover edges out of frame.

## [1.10.0] - 2026-12-12

### Pomodoro countdown timer
- **Menu-bar countdown layered on focus:** Run a Pomodoro countdown on top of any manual, automatic or Activity Rule focus session, or run it stand-alone when you are idle. Choose whether the menu bar replaces the elapsed session timer, places the countdown beside it, or keeps the session timer in front, with an optional depleting circular ring and `MM:SS` or rounded-minute display.
- **Presets, custom lengths and cycles:** Switch between **Classic** (`25 / 5 / 15`), **Extended** (`50 / 10 / 20`), **Sprint** (`15 / 3 / 10`) or **Custom** work, short-break, long-break and rounds-per-cycle lengths, in either **Repeating** cycles or a **Single block**.
- **Quick controls and shortcuts:** Start, pause, resume, skip, extend (`+5 min`) or end a Pomodoro directly from the menu-bar popover, the Today window toolbar, or keyboard shortcuts (`⌥⌘T` to start or end, `⇧⌥⌘T` to pause or resume).
- **Thoughtful breaks, presence and alerts:** Pomodoro breaks integrate with Daybook's Break flow and can mute overlapping passive break reminders while active. Configure whether work completion auto-starts a break, counts overtime (`+MM:SS`), plays a round-end sound, or waits for you, and choose how pausing, stepping away and Agent Hand-Off affect the countdown.
- **Today, History, Settings and Ask Daybook:** Completed rounds appear in a **Pomodoro** tile on Today's Story rail and as round badges on session cards and reports. Configure every option in **Settings › Pomodoro** (with Smart Search and **Restore Defaults…**), or ask Ask Daybook about your Pomodoro rounds and preferences.

## [1.9.1] - 2026-12-09

### Clarity
- **Clearer shared Agent time explanation:** Daybook now explains plainly how your own time, Agent time, and overlapping time appear side by side without double-counting your session totals.

## [1.9.0] - 2026-12-08

### Privacy and browser support
- **Organised Privacy disclosure:** Grouped what Daybook stores locally and what can leave your Mac into calm, scannable sections under **Settings › Privacy & Data**.
- **Site signal on macOS 27:** Enabled opt-in browser site signal support for Safari and Dia on macOS 27.

### Fixes
- **Reliable AI tool disconnection:** Turning off AI coding tool tracking while a tool is mid-connection no longer crashes.

## [1.8.1] - 2026-12-08

### Settings titlebar polish
- **Unified single-row titlebar:** The sidebar toggle and `Search Daybook  ⌘F` bar now sit inline with the macOS window buttons in one sleek top bar, with a crisp divider separating the toolbar from the sidebar and content card.
- **Truly centred search bar:** `Search Daybook  ⌘F` now centres horizontally across the window width at every window size and zoom level instead of shifting left.
- **Calmer opening state:** Opening Settings no longer auto-focuses the search field with a bright blue halo until you click it or press `⌘F`.

## [1.8.0] - 2026-12-08

### AI coding tools and handoffs
- **See when agents need you:** Daybook tracks when your AI coding tools are working and surfaces a calm **Needs your attention** badge only when an agent is genuinely waiting for your approval, answer or review.
- **Honest coding time:** Agent waiting time is kept separate from your own focus minutes — waiting never inflates or subtracts from your coding totals, and working in another repo while an agent waits still credits every minute you spend there.
- **One-click setup in Settings and onboarding:** Connect supported tools (Claude Code, OpenCode, Gemini CLI, Google Antigravity, Cursor and Copilot) with a single switch in **Settings › AI & Agents** or during onboarding, with guided manual setup for Codex App Server, Pi and custom tools.
- **Local and strictly observational:** Connected tools talk privately on this Mac, discard prompts, commands, code and credentials at the boundary, and never approve or modify tool calls.

### Redesigned Settings
- **Organised into focused groups:** Settings groups preferences cleanly under **App**, **Focus**, **Intelligence**, **Presentation** and **Daybook**.
- **Dynamic Smart Search (`⌘F`):** Search with natural phrases (`dark mode`, `20-20-20`, `mx master vibration`, `claude approval`) or minor typos to get ranked instant-jump hits that highlight the matching panel and live inline controls.
- **Cleaner cards and Restore Defaults:** Section titles and info popovers sit cleanly above grouped cards, segmented controls replace cluttered menus, and configurable pages include a **Restore Defaults…** action that resets only that page's preferences without touching your goals, categories, rules or connected agents.

## [1.3.5] - 2026-11-20

### Goals and awards
- **Perfect day and goal awards:** Today's goals now earn a Perfect day when every goal is kept, and individual goals earn awards that stay even after a goal is paused or deleted.
- **Daily limits on a kind of activity:** Set a limit on an activity such as Media or Communication, with fairer judging across closed days.

### Sessions and browsers
- **Split and merge:** Split a session in two and merge it back without changing totals, with automatic split suggestions and remembered category choices.
- **Broader browser support:** Edge, Brave, Opera, Vivaldi and other browsers are recognised accurately, and browser meetings are not flagged as video.

### Fixes
- Hardened session reports and history recovery against damaged files, and ensured splitting, merging and undoing category choices stay reliable across retries.
