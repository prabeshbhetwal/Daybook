# Using Daybook

The detailed guide to the app's surfaces, controls and review tools. For what
the project is and how it is built, start with the [README](../README.md).

## Surfaces

The main window reads one day at a time; History reads the whole record.
Each question has one place, so the same figures are not shown twice. Opening
a historical day never substitutes today's data.

| Surface | Question it answers | Main content |
|---|---|---|
| Story | What happened on this day? | Focus-led summary, chronological stretches, named rest, app use and honest recording gaps; goal, app use, rhythm and streak in the rail |
| Calendar | Which day? | Opens from Go to Date… in History (`Command-J`). Each date shows its focus, or a dot if the Mac only saw app use. A tick marks a met goal, and the month's sum sits in its header |
| Session controls | What should I do now? | The centre of the bar on the story: the activity, its category and Start; while a session runs, the clock, its name and Pause, Step Away and Stop in the same place. Pause keeps recording app use; Step Away records nothing until you're back. An away question, a quiet activity choice or an automatic session's Adopt and Undo appear on a line under the bar only while they exist |
| History | How have my years, months, weeks and days gone? Where is that session? | One timeline that unfolds. It opens on the smallest period holding your whole record: this week's days, this month's weeks, this year's months, or every year. The first view is a headline for the whole record; then, unless the record is all this week, a calendar of months with one cell per day shaded by its focus (none, under 2h, 2 to 5h, 5 to 8h, 8h or more), a legend and a one-line readout of the day you point at, and a click on a day opens it; then those top rows newest first on a timeline, each named beside it and saying its focus and focused days in a sentence, with a thin category bar, and the one holding today drawn as a card. Click a row to open it: a year into its months, a month into its weeks, a week into its days, a day into its sessions, each one step in from its parent; one row is open per level. Each row below the first view shows its focus, its focused days or sessions, and a thin bar per month or day. Nothing is drawn from before the first recorded day or after today. Search at the top, with app and category filters; it reads dates, ranges, weekdays, hours and lengths ("since March", "October and November", "Q3", "9am", "over 1h"), numeric dates in your region's order, and searches the exact words of anything in quotes. The rail describes the deepest open row, or the session you click: category shares, best two hours, goal rates and apps for a period, its best month or day, the day's strip and notes, a session's stretches and full note. Pace, quality and continuity are stated only for the current month, and only when the record supports them |
| Awards | What milestones have I earned? | Achievements derived from recorded evidence, with their criteria |
| Ask Daybook | What does my history say about…? | A question in your own words, answered from your own figures by on-device AI on the Mac (macOS 26 or later, on a Mac that supports it). Open it with the ✦ Ask button beside Settings or `Command-K`; an empty sheet offers four questions to try. Your question, history and answers are not sent anywhere |
| Settings | How should the app behave? | Real persisted controls, privacy evidence and diagnostics |

## Keyboard shortcuts

| Shortcut | Action |
|---|---|
| `Command-1`, `Command-2` | The day's story, History |
| `Command-6` | Awards |
| `Command-7` | The story, with the cursor in the activity field |
| `Command-,` | Settings |
| `Command-F` | Find in History, from anywhere in the window |
| `Command-J` | Go to Date… calendar picker |
| `Option-Command-←`, `Option-Command-→` | Previous Day, Next Day |
| `Command-K` | Ask Daybook, a question about your focus history, from anywhere in the window |
| `Command-+`, `Command-−` | Zoom In and Zoom Out, in the View menu: the whole interface a step larger or smaller, from 80% to 160% |
| `Command-0` | Actual Size: the interface back to 100% |
| Up, Down | In History, move through the rows |
| Return | In History, open or fold the row; select a session |
| Left, Right | In History, fold or open the row |
| Escape | In History, fold the deepest open row |
| `Option-Command-N` | Start focus |
| `Option-Command-P` | Pause, or resume a paused session |
| `Option-Command-A` | Step Away |
| `Option-Command-S` | Stop the session |
| `Option-Command-B` | Take a Break, or End Break |
| `Option-Command-L`, `Option-Command-K` | Put off, or skip, the break that is due |
| `Control-Option-Space` | From any app: start a session, end the running one, or bring up a waiting away card. Record a different chord in Settings › Keyboard, or turn it off there; a chord needs Control or Option, and one another app already holds is refused with the old one kept. Control-Option chords are released while VoiceOver is on, because that is VoiceOver's own modifier |
| `Command-]`, `Command-[` | Next and previous card in the welcome tour |
| Escape | Dismiss a native sheet/app detail or cancel an inline rename |

The Session keys run the same actions as the buttons, and each is unavailable
when the session's state offers no such button: Start only when idle, Step Away
only while running. Settings › Keyboard lists every key, says whether the global
shortcut is working and lets you record another. Settings › General replays the
welcome tour.

## Reading the story

Current work is at the top of the timeline; earlier work and rest continue
downwards. Click an entry's full header to expand it. **Expand All** opens
every entry, every folded quiet run and the **What the Mac did** card under
the day; **Collapse All** (shown while any is open) closes them. Inspect an app from the
rail to see that day's recorded visits. The story is always today. In
History, click a row to open it in place and the rail describes it; **Jump to
date** opens a day straight away. Choose **Arrange Cards** above the side
panel's cards to reorder them. Press a card and drag it: the others move aside to
show where it will land. The arrows on each card, Option-Up and Option-Down, its
right-click menu and VoiceOver's Move Up and Move Down do the same. Press
**Done** or Escape to finish, or **Reset** for the original order.

An expanded entry offers a pencil for renaming and changing category, **See
Full Report**, **Add Note** (typed or dictated in the app), **Continue** or
**Start Again**, and a **•••** menu with **Rename**, **Edit Note** and
**Remove**. **Remove** works on a past day in History too; the time then
reads as outside sessions, and Undo brings it back for 7 days. Notes belong to the exact stretch they were written on and
are kept beside the session archive, never inside it, so a note can never alter
recorded time or an Undo. Where power was observed while a stretch ran, the
entry shows it factually (**Battery · 78% → 64%**, **Plugged in** or
**Plugged in, charging**), and a stretch with no observation shows no power
line at all rather than an invented reading.

## Starting focus

When starting focus, choose a suggestion from the activity field's menu or
write your own name. Choosing an item only fills the draft. Start explicitly to
begin work; started names are remembered locally for reuse. **Work type** is a
separate, labelled classification, not a restriction on the name you can enter.

The compact menu-bar popover intentionally remains Focus-only. It provides the
current action, up to three continuation choices, quiet break context, and
**Open Daybook**, **Settings** and **Quit**. Opening the app reveals
the Story with the session controls in its bar; **Session controls** or
`Command-7` put the cursor in the activity field.

## Activity rules

**Activity rules** (Settings → Automation) are opt-in. Each rule names an
activity, a work type, the applications that belong to it and how long an app
must be in front before the activity begins (30 s to 30 min; 3 min by default).
When rules are on they replace guessing from the app in front rather than run beside it.
One activity owns any moment: an app that belongs to several rules records its
use once and asks a quiet choice (for example **Coding or Research?**) in the
session controls and the menu panel instead of starting two sessions. Rules
only start a session when none is running: once one is going, moving to
another rule's apps does not switch it, so alternating between a browser and
an editor stays one session until you stop it or step away. An explicit
activity you started is never relabelled. Every automatic start says
why it happened and offers **Undo**; the application picker lists installed
apps from the standard application folders and apps already observed, with
**Add application…** for anything missed.

With rules off, Daybook can guess instead (on by default). A session starts
after about 5 minutes of steady work in work apps (Coding, Writing & AI and
Design) and is counted back to when that work began. A glance at a work app
starts nothing. When you leave your work apps for more than about two minutes,
the session pauses from the moment you left. An app that only calls itself a
productivity app is not counted as work until you say so in App Categories.

After you press **Stop** or **Undo**, nothing starts by itself, by guess or by
rule, until you have been away from your work apps for 10 minutes. Time in
other apps, on a break, away or asleep all counts. Reading in a work app
without typing does not.

Break reminders, praise, the Pomodoro notice and a Pomodoro break that starts
by itself wait while you are in a call: while another app is using the
microphone or a camera, or a calling app is keeping the display awake. A macOS
Focus does not hold them. The menu bar panel offers the same answers as a break
reminder for as long as the break is due.

## Correcting a session

Expand its entry and click the pencil beside its title to rename it or change
its category, or choose **Rename** in the entry's **•••** menu. The change
applies to that stretch only: other stretches and other days keep theirs. Time
boundaries and app-use evidence never change. A failed save leaves the old record intact and
exposes Retry. The saved-action row sits beside the affected interval, so
changing a session to Break does not remove its **Undo**. Undo restores only
the corrected field and preserves later work. Running work retains its type and
thread identity on relaunch.

Away decisions also have a saved-action row with **Undo**. A break you named in
the prompt reads by that name; an unnamed one offers **Name it**. Undo makes
that interval uncounted and reopens its classification in place; subsequent
work is unchanged. The latest away receipt survives relaunch. Re-answering can
count the original interval as focus, record it as a break or leave it
uncounted without replaying the current-session transition. Conflicting later
edits are protected, storage failures remain retryable, and interrupted writes
cannot insert the same interval twice. Historical reclassification does not
evict unrelated newer work when the archive is full. Cross-day actions disclose
their full scope before Undo. A failed answer keeps the question and typed
reason visible, including in the popover and away prompts; its Retry cannot
save a different correction made elsewhere.

Removing a session and changing how a break counts ask first, with a
**Don't ask again** tick. Ticked and confirmed, the next one happens without
the question; Undo still reverses it. Settings › General › Confirmations turns
either question back on. Deleting a rule, resetting a category and discarding
an unsaved note always ask, because Undo cannot reverse them.

## How the figures are counted

Historical sessions and app use are clipped by local calendar day, so a
cross-midnight session contributes only its proper portion to each day.
History's row bars are logged focus, one per month or day; focus averages use
focused days. The daily goal ring uses focused-active credit. Running focus is
included in the day's story and in
History without writing synthetic records into the archive.

The Story preserves separate stretches of resumed work so a later stretch does
not swallow a break or recording gap. Gaps are not assumed to be work or rest.
An app-only day still displays its observed use. Each History row states its
focused time; the rail adds recorded app use and, for a day, the longest stretch.

The headline says time **logged across focus sessions**. That total can exceed
recorded app use without an arithmetic error: these are independently recorded
measures, and uncovered session time is disclosed separately. An opened session
lists what its time was spent on as a tree, category by category, with the apps
and their times in the order they happened. It does not infer typing intensity.

## Settings

Settings opens in its own window. Its pages are grouped under App, Focus,
Intelligence and Daybook, with Focus split into Tracking and Rhythm, and a
search finds any control.

| Page | Controls and information |
|---|---|
| General | Open at login, the menu bar icon and time, the Dock icon, whether removing a session or changing how a break counts asks first, and the welcome tour |
| Appearance | Theme, interface density and zoom (80% to 160%, the same steps as the View menu) |
| Story & History | Story timestamps, expanding entry details, folding quiet stretches and how many apps and visits a card shows |
| Keyboard | The global shortcut and the window's keys |
| Haptics | Trackpad and MX Master 4 feedback |
| Sessions & Goals | The daily focus goal, category and app goals, usual pace, the streak's daily minimum, milestones, the category new sessions start as, the shortest session kept and continuing an ended session |
| Session Categories | The categories you file sessions under, with their colours, icons and daily goals |
| App Categories | What kind of work each app counts as, filtered by Recently used, Changed by you or All apps |
| Automation | Guessing sessions from the app in front, and Activity rules |
| Away | When a quiet spell pauses a session, and when Daybook asks what the gap was |
| Breaks | Whether to be reminded, the rhythm, weekday plans, overrides, working hours, eyes and long stretches, and the break-over sound |
| Pomodoro | The timer and presets, its menu bar layout, pauses, rounds and alerts |
| AI & Agents | Apps and agents working for you, AI coding tools, recorded agent history, Ask Daybook, On-device AI and Hand off to agent |
| Permissions | Each thing macOS can be asked to allow, what it is for and whether it is granted |
| Privacy & Data | App recording, Site signal, Sync and Sharing, backups, the data folder, the privacy policy and support |
| About & Updates | Update checks, the version, release notes and diagnostics |

Each panel carries a circled "i" at its top right, on the title's line. Click
it, or press Space or Return on it, and a card names every control in the
panel and what it changes, in plain words; Escape or a click elsewhere closes
it, and one is open at a time. A few panels that already say all they do
(Getting started, Data folder, Diagnostics) have none.

Each page or changed search result opens at its first control; search retains
the result's group context. Long paths and recovery text wrap and are
selectable. System appearance clears the override and follows macOS; Reduce
Motion always follows the system. The window always opens on the day's story.
Recent-visit limits never reduce totals, and the app detail can reveal its
full list for the day. Unsupported sync, export, retention and
destructive data controls are not presented as working features.

### Apps working for you

With no key or click for a while, a session pauses and asks about the time on
return. A screen kept on, by a keep-awake app for example, does not change
that: it cannot tell watching an app work from lunch. What can is the work
itself: an AI agent stepping through a task, a render, an export, a build.
**Agent at work**, on Settings › AI & Agents, chooses what that time is:

| Choice | While an agent or app works and you only watch |
|---|---|
| Track separately (default) | The session stays open and records the agent's time apart from yours on its own lane; goals count only your time |
| Count with my time | The session keeps counting, and unattended agent time counts toward goals up to **Unattended agent time counts for** |
| Pause the session | The clock stops, as it does behind a film, and nothing is asked. A key or click carries on |
| Treat it as time away | Apps at work change nothing |

Daybook can tell work is going on in two ways, surest first:

- **The agent tells it** (exact). **Copy Setup Message** puts a request on the
  clipboard; paste it into any agent that supports hooks (Claude Code, Codex,
  Gemini CLI, Cursor) and it adds hooks that run
  `notifyutil -p com.prabesh.daybook.agent-activity` as it starts and finishes
  each step. Any script can post the same notification.
- **It notices by itself** (on by default, no setup, any app). Every 20
  seconds of quiet in a session, Daybook reads two counters per app: bytes
  sent, from macOS's own `nettop`, and processor time, from the system's
  per-process usage. Neither needs a permission, and neither says what was
  sent or done. An app is at work when, across the last minute and in at
  least two of three readings, it sent 200 KB or more (a cloud AI agent
  uploads the whole conversation with each step) or kept a whole core busy (a
  render, an export, a build, a local AI model). Only apps used in this
  session count, so a sync, a backup or an app you never touched does not;
  for sending, so do coding and AI apps, which covers an agent at work in a
  window you have not touched. A call or media app never counts, nor one
  being watched. Received bytes are not counted, because an idle
  editor downloads updates and chatter. Any steady upload or heavy job from a
  counted app counts while it lasts, a large `git push` included. Work done
  only on the graphics chip, or in `tmux` or `screen` (whose processes belong
  to no app), is not seen this way; an agent's hooks still work there.

An agent's window in front, or a keep-awake app such as Amphetamine, Caffeine,
KeepingYouAwake or `caffeinate` holding the screen on, is never a sign of work:
both stay exactly so after you walk away.

Once an agent itself says it is working, through a hook, a connected tool or
T3 Code, the first three minutes without a key or click stay yours and the rest
is the agent's. Work Daybook only notices waits for **Pause after no input
for**. With **Count with my time**, the agent's time starts at your last key or
click, so none of it is lost.

With no session running, or on a break, work an agent reports is kept in
**Agent History** instead, which shows your time and the agent's for today, this
week, last week or the last 90 days, and by project for connected tools.

Signs of work up to five minutes apart are one stretch. A single step that
runs longer than **Pause after no input for** with no sign can still pause the
session. Once a session has paused for quiet, later work does not resume it;
your own key or click does.

Work counts only while the screen is on and unlocked. Past **End session
after** without a key or click, Daybook takes it that you have left, however
busy an app still is, and the session ends at your last key or click: an
app's work while you were gone is not kept.

### Backups

A backup copies the data folder and the app's preferences into a new dated
folder under **Daybook Backups**, in iCloud Drive or a folder you choose with
**Choose Folder…** (another disk, another service's synced folder, a network
share). **Back up automatically** offers Off (the default), Every 6 hours,
Every day and Every week. Every install, new or updated, starts with backups
off, so nothing uploads history without your choice; today's story offers them
once, with **Back up every day** or **Not now**.
Changing where backups go starts that destination afresh: the next check backs
up there. The running app checks every half hour, a minute
after launch and on wake, so a Mac that was asleep or shut down at the due
time backs up soon after. Automatic backups are named with "(automatic)" and
are kept **Forever** by default, or for a year, 3 months, a month, 2 weeks or
a week; expired ones go to the Trash at the next backup, the newest always
stays, and a backup made with **Back Up Now** is never removed. Settings shows
whether iCloud Drive is on, the last backup and whether it has finished
uploading to iCloud, the next one, and why the latest attempt failed if it did:
iCloud Drive off, or the chosen folder's disk not connected. A failed attempt
is retried at the next check, and a copy that fails part-way leaves nothing
behind. The data folder is cloned where the app writes it, so a backup never
catches a file mid-write, and the slow copy to iCloud Drive or another disk
runs in the background.

## Review modes

A local build (`./build.sh --test`) also has review modes. A released download
leaves them out.

```bash
./Daybook.app/Contents/MacOS/Daybook --gallery
./Daybook.app/Contents/MacOS/Daybook --snapshot ./snapshots
FC_SNAPSHOT_ONLY=welcomeStep ./Daybook.app/Contents/MacOS/Daybook --snapshot ./snapshots
FC_SNAPSHOT_ZOOM=1.4 ./Daybook.app/Contents/MacOS/Daybook --snapshot ./snapshots
./Daybook.app/Contents/MacOS/Daybook --onboarding
./Daybook.app/Contents/MacOS/Daybook --fixture-window reviewHistorySelection
./Daybook.app/Contents/MacOS/Daybook --fixture-window storyDecision
./scripts/build-fixture-app.sh storyShape
```

These review modes use `SnapshotScenario`, temporary archives and isolated
preferences. `--fixture-window` opens the real production shell with an
injected fixture clock and no live-history coordinator or system monitors. Use
it for native sheets, keyboard focus, appearance, corrections and navigation;
fixture changes are disposable. `--snapshot` renders light/dark day stories,
History opened to a day, with a session picked, searched and with three days recorded, session controls, Settings, Awards, the
tour's opener and first step, and compact prompts through offscreen AppKit
hosting, including native controls and real scroll views.
`FC_SNAPSHOT_ONLY=<scenario>` renders one scenario; the whole matrix takes
several minutes. `FC_SNAPSHOT_ZOOM=<scale>` renders at a zoom, 1.4 for 140%,
snapped to the nearest step, and Settings shows that zoom on its slider; a
zoomed image's name ends in `-zoom140`, and a value that is not a number is
reported and rendered at 100%. The two can be combined. `--onboarding` forces the tour on a Mac that has already
answered it.

The snapshot composition is static, so it cannot establish native interaction
behaviour; a successful PNG count is not a visual or interaction acceptance
result. Fixture stores also disable the operational ticker so real idle sampling
cannot advance or pause their synthetic sessions.

For native UI automation, use the app emitted by `build-fixture-app.sh`. It has
a separate bundle identifier and a fixture-only executable; even a relaunch
with no arguments cannot construct the production coordinator or open normal
data. The scenario lives in that disposable bundle's metadata. Do not give
automation tools a copy of the production executable and rely solely on
`--fixture-window`: Launch Services or the tool may relaunch it without those
arguments.
