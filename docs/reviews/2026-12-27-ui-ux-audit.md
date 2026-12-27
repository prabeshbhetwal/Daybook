# UI and UX audit, 27 December 2026

Scope: every screen of Daybook 1.16.0, read from the source and from 72 rendered
screenshots. Tracked in PRO-136.

Eight reviewers each took one area, and a second pass tried to disprove every
finding. A final pass looked for what the eight had missed; its ten findings
(CMP) did not get the second pass.

| | Fixed on this branch | Open | Total |
|---|---|---|---|
| High | 5 | 0 | 5 |
| Medium | 32 | 65 | 97 |
| Low | 22 | 94 | 116 |
| **All** | **59** | **159** | **218** |

One more finding, RAIL-23, was disproved. Some problems were reported from two
areas, so the number of separate problems is a little lower.

"Fixed" means the code has changed on the branch. The pull request records what
was compiled, checked and looked at on a Mac.

## What belongs where

| Item | Was | Now | Why |
|---|---|---|---|
| Review Today | Last line of the day column, bottom left | Beside the date | The day runs newest first, so the bottom moved further away all day |
| Today’s briefing | Under the last side panel card, bottom right, folded shut | Top of the side panel | It is a morning summary, and it sat below everything it introduces |
| Yesterday’s recap | Its own prompt under the cards | Inside the briefing | One morning place instead of two |
| Wrap Up Today | A third end-of-day prompt | **Summarise Today**, inside the review | One end-of-day place instead of three |
| Arrange Cards | A pencil alone under the last card | Above the cards, with its name | An unlabelled pencil did not say what it did, and it moved as the cards grew |

## What is left

| Issue | Covers |
|---|---|
| PRO-137 | Four decisions for the owner: weekends in Insights, the shortcut during a break, the best-hours rule, and sheets or pages |
| PRO-138 | The day’s timeline, side panel and navigation |
| PRO-139 | History, session reports and the date picker |
| PRO-140 | Projects |
| PRO-141 | Awards, Agent History, sharing and prompts |
| PRO-142 | Settings and the welcome tour |
| PRO-143 | Menu-bar panel, Ask and the shared design |

## Every finding

Line numbers are those of version 1.16.0.

### Today: side panel

| ID | Severity | Finding | Where | Status |
|---|---|---|---|---|
| RAIL-01 | High | Dragging a card onto the card directly below it does nothing, yet it feels accepted | `Surfaces/Story/StoryRail.swift:785` | Fixed |
| RAIL-02 | Medium | Arrange mode has no lifted card, no gap and no insertion line; replace the drag | `Surfaces/Story/StoryRail.swift:260` | Fixed |
| RAIL-05 | Medium | Gaps, dividers and the space under the cards reject the drop; the only 'end' target is unmarked | `Surfaces/Story/StoryRail.swift:114` | Fixed |
| RAIL-06 | Medium | Arrange outline is a dashed line drawn through the content edge, with no card behind it | `Surfaces/Story/StoryRail.swift:264` | Fixed |
| RAIL-08 | Medium | Buttons inside cards stay live while arranging | `Surfaces/Story/StoryRail.swift:202` | Fixed |
| RAIL-10 | Medium | Arrange, Done and Reset sit under the last card, as an unlabelled pencil | `Surfaces/Story/StoryRail.swift:123` | Fixed |
| RAIL-14 | Medium | The code gives no scrolling during a drag, though the end target is below the fold (plausible, not proved) | `Surfaces/Main/MainWindowView.swift:304` | Fixed |
| RAIL-15 | Medium | Yesterday's recap, Wrap Up Today and Today's briefing are stranded beneath the pencil | `Surfaces/Story/StoryRail.swift:125` | Fixed |
| RAIL-16 | Medium | 'Most focus' names an app that may not have been used in focus | `Surfaces/Story/TimeOfDayChart.swift:124` | Open |
| RAIL-03 | Low | After an aborted drag, text dropped from another app reorders the rail | `Surfaces/Story/StoryRail.swift:785` | Fixed |
| RAIL-04 | Low | A rail card dropped into any text field types its internal name (plausible, not proved) | `Surfaces/Story/StoryRail.swift:269` | Fixed |
| RAIL-07 | Low | Rail tiles are not cards even when reading | `Surfaces/Story/StoryRail.swift:116` | Fixed |
| RAIL-09 | Low | Escape keeps every change; there is no way to back out of an arrangement | `Surfaces/Story/StoryRail.swift:56` | Fixed |
| RAIL-11 | Low | Keyboard focus is lost when a card reaches the top or bottom (plausible, not proved) | `Surfaces/Story/StoryRail.swift:826` | Fixed |
| RAIL-12 | Low | The hidden Pomodoro card moves invisibly and leaves a stray Reset | `Surfaces/Story/StoryRail.swift:192` | Fixed |
| RAIL-13 | Low | Entering or leaving arrange mode rebuilds every card | `Surfaces/Story/StoryRail.swift:207` | Fixed |
| RAIL-27 | Low | Moving the goals card on a past day calls it Today's goals | `Core/StoryTileKind.swift:11` | Fixed |
| RAIL-17 | Low | Time of day chart has no legend, no scale and no 'now' | `Surfaces/Story/TimeOfDayChart.swift:13` | Open |
| RAIL-18 | Low | On this Mac repeats the goal's figure and uses three tints of one blue | `Surfaces/Story/StoryRail.swift:581` | Open |
| RAIL-19 | Low | On this Mac opens the day reading '0s recorded app use' | `Surfaces/Story/StoryRail.swift:565` | Open |
| RAIL-20 | Low | Pomodoro is an all-text card, and a skipped round leaves a bare or empty one | `Surfaces/Story/StoryRail.swift:380` | Open |
| RAIL-21 | Low | The goal ring is small and empty in the middle | `Surfaces/Story/GoalExplanation.swift:41` | Open |
| RAIL-22 | Low | 'What counted?' shows a three-colour bar with no key and accounting jargon | `Surfaces/Story/GoalExplanation.swift:97` | Open |
| RAIL-23 | Low | Site limits sit in the goals card as permanently dead rows | `Surfaces/Story/StoryRail+SiteLimits.swift:27` | Refuted |
| RAIL-24 | Low | Awards moves between cards and vanishes on past days | `Surfaces/Story/StoryRail.swift:443` | Open |
| RAIL-25 | Low | The streak strip shows 14 anonymous pills and a sentence | `Surfaces/Story/StoryRail.swift:700` | Open |
| RAIL-26 | Low | Each card hovered during a drag recalculates the whole rail | `Surfaces/Story/StoryRail.swift:766` | Open |
| RAIL-28 | Low | With app recording off, every limit repeats the same notice | `Surfaces/Story/StoryRail.swift:541` | Open |

### Today: the day’s timeline

| ID | Severity | Finding | Where | Status |
|---|---|---|---|---|
| TT-01 | High | Naming a recorded break replaces it with a green "Session renamed" row | `App/SessionStore+StoryDetails.swift:284` | Fixed |
| TT-02 | Medium | A folded run of quiet stretches is stamped with the start of its last stretch | `Surfaces/Today/DayStory.swift:312` | Fixed |
| TT-03 | Medium | Every past edit stays as an unnamed green row in the day | `App/SessionStore+StoryDetails.swift:249` | Open |
| TT-04 | Medium | Closed session cards are text only, with no picture of the session | `Surfaces/Today/DayStory.swift:447` | Open |
| TT-05 | Medium | Gaps are drawn as full cards and can outnumber the sessions | `Surfaces/Today/StoryGapCard.swift:28` | Open |
| TT-06 | Medium | The automation notice sits above the day all day and cannot be dismissed | `Surfaces/Story/StoryColumns.swift:188` | Open |
| TT-07 | Medium | A past day with nothing recorded shows only a date and a blank column | `Surfaces/Today/DayStory.swift:624` | Open |
| TT-09 | Medium | Break rows inside a session show no time | `Surfaces/Today/SessionChronologyTreeView.swift:309` | Open |
| TT-10 | Medium | Each break row carries a disclaimer and up to three controls | `Surfaces/Story/StoryBreakRow.swift:80` | Open |
| TT-11 | Medium | Name and category offers are loose paragraphs at the very end of the day | `Surfaces/Story/StoryColumns.swift:225` | Open |
| TT-17 | Medium | The open card offers the same actions twice or more | `Surfaces/Today/DayStory.swift:1069` | Open |
| TT-18 | Medium | Notes sit under the action row and leave no trace on a closed card | `Surfaces/Today/DayStory.swift:973` | Open |
| TT-08 | Low | An opened quiet run folds itself shut when a new stretch is recorded | `Core/StoryQuietRun.swift:40` | Fixed |
| TT-14 | Low | Expand All also opens the measurement explainer | `Surfaces/Story/StoryColumns.swift:163` | Fixed |
| TT-15 | Low | Expand All skips "No input" cards that do open | `Surfaces/Today/DayStory.swift:142` | Fixed |
| TT-12 | Low | The day's lists run in opposite directions | `Surfaces/Today/SessionChronologyTreeView.swift:137` | Open |
| TT-13 | Low | Mac events are told up to three times in one day | `Surfaces/Today/DayStory.swift:281` | Open |
| TT-16 | Low | With a session running, Today offers Collapse All and hides Expand All | `Surfaces/Today/DayStory.swift:26` | Open |
| TT-19 | Low | The reopened away question uses different answers from the first one | `Surfaces/Story/StoryDecisionRow.swift:45` | Open |
| TT-20 | Low | A change that Undo reverses is gated by a paragraph-long dialog | `Surfaces/Story/StoryBreakRow.swift:319` | Open |
| TT-21 | Low | The leisure row has no card and sits out of line with its dot | `Surfaces/Story/LeisureBlockRow.swift:23` | Open |
| TT-22 | Low | The rule line breaks under an opened quiet run at the end of a day | `Surfaces/Today/DayStory.swift:313` | Open |
| TT-23 | Low | The phase strip is built and checked but never shown | `Surfaces/Story/SessionPhaseStrip.swift:27` | Open |
| TT-24 | Low | Remove disappears from the menu without saying why | `Surfaces/Today/DayStory.swift:687` | Open |
| TT-25 | Low | Loose app use calls unrecorded minutes "paused" | `Surfaces/Story/StoryAppDetail.swift:180` | Open |
| TT-26 | Low | Power is repeated on rows across the timeline | `Surfaces/Today/DayStory.swift:256` | Open |

### Window, navigation and placement

| ID | Severity | Finding | Where | Status |
|---|---|---|---|---|
| NAV-02 | High | Closing Projects discards typed notes and accomplishments without asking | `Surfaces/ProjectHistoryView.swift:230` | Fixed |
| NAV-01 | Medium | "View Yesterday" strands the reader on a past Story with no visible way back to today | `Surfaces/Story/TodayNotes.swift:102` | Fixed |
| NAV-03 | Medium | Review Today is the last line of the page, although the store already works out when to offer it | `Surfaces/Main/MainWindowView.swift:337` | Fixed |
| NAV-05 | Medium | The Yesterday recap is a morning prompt placed below every card, against its own documentation | `Surfaces/Story/StoryRail.swift:126` | Fixed |
| NAV-13 | Medium | Dropping a card on the one directly below it does nothing, yet plays the drop haptic | `Surfaces/Story/StoryRail.swift:281` | Fixed |
| NAV-14 | Medium | "Open Settings" on the recording-off notice opens whichever Settings page was last used | `Surfaces/Story/StoryColumns.swift:175` | Fixed |
| NAV-19 | Medium | The welcome tour describes things that are not on the page | `Core/FirstRun.swift:354` | Fixed |
| NAV-08 | Medium | The review opens as a column of explanatory sentences instead of a summary | `Surfaces/DailyReviewView.swift:32` | Open |
| NAV-09 | Medium | Following anything from the review closes it with no way to return | `Surfaces/DailyReviewView.swift:401` | Open |
| NAV-10 | Medium | Insights, Projects and Agent History are modal sheets, so the main reading areas cannot be moved between | `Surfaces/Main/MainWindowView.swift:170` | Open |
| NAV-04 | Low | Today's briefing repeats what is already on screen and hides it behind a chevron at the bottom of the rail | `Surfaces/Story/TodayBriefing.swift:11` | Fixed |
| NAV-06 | Low | Three end-of-day prompts with near-identical names do different things in opposite corners | `Surfaces/Story/TodayNotes.swift:111` | Fixed |
| NAV-07 | Low | Panels open under one name and then introduce themselves under another | `Surfaces/DailyReviewView.swift:66` | Fixed |
| NAV-12 | Low | The arrange pencil floats alone between the last card and the briefing | `Surfaces/Story/StoryRail.swift:163` | Fixed |
| NAV-11 | Low | Awards has no fixed home and its link moves between two cards | `Surfaces/Story/StoryRail.swift:443` | Open |
| NAV-15 | Low | The Pomodoro toolbar button promises to start but opens a panel, and shows no time while running | `Surfaces/Popover/PopoverPomodoroSection.swift:509` | Open |
| NAV-16 | Low | When the bar is short of room, History loses its word first and Ask keeps its word longest | `Surfaces/Main/StoryChromeBar.swift:321` | Open |
| NAV-17 | Low | Agent History lives only in History, opens on Today, and stays there for people with no agents | `Surfaces/Main/StoryChromeBar.swift:74` | Open |
| NAV-18 | Low | How Daybook measures today takes the best spot on the page for a permanent help text | `Surfaces/Story/StoryColumns.swift:270` | Open |
| NAV-20 | Low | The backup offer holds the top of the rail until answered, and its text and button disagree | `Surfaces/Story/BackupOfferNotice.swift:14` | Open |
| NAV-21 | Low | Sharing is three levels down in Settings, including the teammates' results | `Surfaces/Settings/SettingsGroups+Data.swift:47` | Open |
| NAV-22 | Low | The review cannot look back after midnight | `Surfaces/DailyReviewView.swift:27` | Open |
| NAV-23 | Low | The same place is called Today, Story and the day's story | `App/MainWindowModel.swift:21` | Open |

### Insights and figures

| ID | Severity | Finding | Where | Status |
|---|---|---|---|---|
| INS-01 | Medium | Insights is five full-width blocks of sentences with one small chart, although the data for a full card grid already exists | `Surfaces/WorkPatternsView.swift:10` | Fixed |
| INS-03 | Medium | Insights counts stretches as sessions, so its session counts differ from History | `Core/WorkPatterns.swift:389` | Fixed |
| INS-04 | Medium | One recorded break is enough to suggest a break length, and lunch or away time counts as a break | `Core/WorkPatterns.swift:671` | Fixed |
| INS-06 | Medium | The five-day comparison counts the day it was started, so it compares a part-day with a full week | `Core/WorkPatterns.swift:772` | Fixed |
| INS-07 | Medium | Break counts compare an unfinished week with a finished one | `Surfaces/WorkPatternsView.swift:103` | Fixed |
| INS-08 | Medium | One long evening can be named the strongest window and is then promoted on Today | `Core/WorkPatterns.swift:464` | Fixed |
| INS-10 | Medium | Insights ignores the Mac's 24-hour clock and builds a date formatter for every label | `Core/WorkPatterns.swift:281` | Fixed |
| INS-11 | Medium | The only chart has no hover, no values and does not mark the window named under it | `Surfaces/WorkPatternsView.swift:208` | Fixed |
| INS-12 | Medium | The pause coverage sentence is printed twice, with three more disclaimers around it | `Surfaces/WorkPatternsView.swift:106` | Fixed |
| INS-14 | Medium | Internal identifiers are printed to the user | `Surfaces/WorkPatternsView.swift:193` | Fixed |
| INS-25 | Medium | Up to four near-identical rate sentences are stacked for one comparison | `Surfaces/WorkPatternsView.swift:97` | Fixed |
| INS-02 | Medium | Weekend work is missing from every Insights figure, while the code comment says it is counted | `Core/WorkPatterns.swift:225` | Open |
| INS-09 | Medium | Insights and History can name different best hours under two different names | `App/SessionStore+InsightRange.swift:57` | Open |
| INS-15 | Medium | Adopting a suggestion gives no confirmation or undo and may not affect today | `Surfaces/WorkPatternsView.swift:131` | Open |
| INS-16 | Medium | The 'experiment' tests nothing, and its Review button shows nothing new | `Surfaces/WorkPatternsView.swift:147` | Open |
| INS-17 | Medium | Today's pace appears under 'This month so far' | `Surfaces/History/HistoryJournalRail.swift:360` | Open |
| INS-19 | Medium | Category goal days re-judge past days by today's goal and count today as missed | `App/SessionStore+InsightRange.swift:332` | Open |
| INS-22 | Medium | The month rail rebuilds an unused week surface and scans the whole archive once per day | `App/SessionStore+Insights.swift:336` | Open |
| INS-13 | Low | The sheet has two titles, 'Insights' and 'Work patterns', followed by a sentence about backups | `Surfaces/WorkPatternsView.swift:44` | Fixed |
| INS-05 | Low | A break or focus stretch that crosses midnight is split in two | `Core/WorkPatterns.swift:648` | Fixed |
| INS-18 | Low | Month insight tiles are text only although the tile can already draw charts | `Surfaces/Insights/InsightSection.swift:27` | Open |
| INS-20 | Low | 'Inside a focus session' includes paused time, and starting a session lowers the switch rate | `Core/DashboardStats.swift:510` | Open |
| INS-21 | Low | The continuity detail says active days are full days but includes today | `App/SessionStore+Insights.swift:213` | Open |
| INS-23 | Low | 'See evidence and try a focus window' opens a page where no window can be tried | `Surfaces/Story/TodayBriefing.swift:33` | Open |
| INS-24 | Low | Work around midnight can never be the best window | `Core/WorkPatterns.swift:474` | Open |

### History, reports and Projects

| ID | Severity | Finding | Where | Status |
|---|---|---|---|---|
| HI-01 | High | Projects buries notes, dated work and accomplishments under every session ever recorded | `Surfaces/ProjectHistoryView.swift:486` | Fixed |
| HI-03 | Medium | The session report calls time 'focused' for categories that do not count as focus | `Surfaces/Story/SessionReportView.swift:267` | Fixed |
| HI-28 | Medium | History rail tiles have no card surface, so the rail reads as loose text | `Surfaces/Story/StoryRail.swift:797` | Fixed |
| HI-02 | Medium | The full session report has no chart of the session | `Surfaces/Story/SessionReportView.swift:178` | Open |
| HI-04 | Medium | App rows in History promise 'Inspect recorded visits' but replace the page with a search | `Surfaces/Story/StoryAppDetail.swift:25` | Open |
| HI-05 | Medium | Clicking an app in a month's rail drops the month and searches all time | `Surfaces/History/HistoryJournalRail.swift:347` | Open |
| HI-06 | Medium | Opening a search result throws the search away | `Surfaces/History/HistorySearchList.swift:65` | Open |
| HI-07 | Medium | The same category split is drawn in different colours and groupings side by side | `Surfaces/History/HistoryJournalRail.swift:192` | Open |
| HI-13 | Medium | The day grid has 12-point click targets and leaves much of the column empty | `Surfaces/History/HistoryDayGridView.swift:21` | Open |
| HI-17 | Medium | The 'Each day' search chart always spans the whole record | `Surfaces/History/HistorySearchColumn.swift:128` | Open |
| HI-18 | Medium | A broad search rebuilds every matching day on the main thread on each redraw (plausible, not proved) | `Surfaces/History/HistorySearchList.swift:167` | Open |
| HI-19 | Medium | Three entry forms stand open on every project | `Surfaces/ProjectHistoryView.swift:547` | Open |
| HI-21 | Medium | Sessions listed in a project cannot be opened | `Surfaces/ProjectHistoryView.swift:493` | Open |
| HI-22 | Medium | Project list and project detail share one scroll | `Surfaces/ProjectHistoryView.swift:210` | Open |
| HI-20 | Low | Each project session row prints its duration twice | `Surfaces/ProjectHistoryView.swift:503` | Fixed |
| HI-08 | Low | The app legend on a search card uses one identical blue swatch for every app | `Surfaces/History/HistorySessionCard.swift:177` | Open |
| HI-09 | Low | The History rail heading repeats the figures already in the column headline | `Surfaces/History/HistoryJournalRail.swift:188` | Open |
| HI-10 | Low | 'Best two hours' is a sentence although the 24-hour data for a chart is already computed | `Surfaces/History/HistoryJournalRail.swift:201` | Open |
| HI-11 | Low | 'This month so far' is three stacked sentences with no picture | `Surfaces/History/HistoryJournalRail.swift:353` | Open |
| HI-12 | Low | Every month row repeats the full category legend in text | `Surfaces/History/HistoryPeriodRow.swift:55` | Open |
| HI-14 | Low | Day strips have no hour axis, labels or hover | `Surfaces/History/HistoryTreeRow.swift:178` | Open |
| HI-15 | Low | An empty day's strip is out of line with the days around it | `Surfaces/History/HistoryTreeRow.swift:136` | Open |
| HI-16 | Low | Each empty day and week draws its own 'nothing recorded' row | `Surfaces/History/HistoryTreeRow.swift:230` | Open |
| HI-23 | Low | Undo for project changes sits far from where they are made | `Surfaces/ProjectHistoryView.swift:300` | Open |
| HI-24 | Low | The session rail lists stretches as lines of times | `Surfaces/History/HistoryJournalRail.swift:432` | Open |
| HI-25 | Low | The search placeholder changes every 3.5 seconds for as long as History is open | `Surfaces/History/HistoryFind.swift:151` | Open |
| HI-26 | Low | The session report header stacks up to seven lines of text under five figures | `Surfaces/Story/SessionReportView.swift:217` | Open |
| HI-27 | Low | The app popover lists visits without showing when in the day they fell | `Surfaces/Story/StoryAppDetail.swift:98` | Open |
| HI-29 | Low | A rename field and an always-enabled Rename button stand permanently on each project | `Surfaces/ProjectHistoryView.swift:401` | Open |

### Awards, Agent History, sharing and prompts

| ID | Severity | Finding | Where | Status |
|---|---|---|---|---|
| awd-1 | Medium | The Longest stretch award can still show an impossible or misleading length | `App/SessionStore+Awards.swift:50` | Fixed |
| awd-14 | Medium | Sharing previews show internal category ids instead of category names | `Core/SharingWorkspace.swift:403` | Fixed |
| awd-4 | Medium | A celebration can immediately replace the automatic-session card that carries Undo | `App/AppCoordinator.swift:287` | Fixed |
| awd-10 | Medium | Agent History repeats its evidence word on every line | `Surfaces/Focus/AgentHistoryView.swift:208` | Open |
| awd-12 | Medium | Agent History is a text report with no picture of when agents ran | `Surfaces/Focus/AgentHistoryView.swift:265` | Open |
| awd-15 | Medium | The team preview writes up to 800 days as sentences | `Surfaces/SharingWorkspaceView.swift:305` | Open |
| awd-17 | Medium | Refresh contributions gives no answer when the team folder is empty | `Surfaces/SharingWorkspaceView.swift:627` | Open |
| awd-18 | Medium | The full-screen away question can be answered by the first Space or Return typed on return (plausible, not proved) | `Surfaces/AwayPrompt/AwayFullPrompt.swift:169` | Open |
| awd-19 | Medium | The small away card gives four answers without saying what each does | `Surfaces/AwayPrompt/AwayQuickPanel.swift:46` | Open |
| awd-2 | Medium | Every award looks the same: one dotted circle if unearned, one blue disc if earned | `Surfaces/Awards/AwardsView.swift:68` | Open |
| awd-20 | Medium | The eyes reminder floats a paragraph on screen for 12 seconds | `App/AppCoordinator.swift:875` | Open |
| awd-3 | Medium | Award progress is a text fragment, and half the cards never say the target | `Core/Awards.swift:115` | Open |
| awd-6 | Medium | The milestone card compares a part day with the whole of last week's day | `Core/RewardEngine.swift:108` | Open |
| awd-7 | Medium | Raising the daily goal takes away awards already earned | `Core/Awards.swift:75` | Open |
| awd-11 | Low | Agent History says the same unknown fact three times | `Surfaces/Focus/AgentHistoryView.swift:175` | Fixed |
| awd-13 | Low | Agent History prints its title twice | `Surfaces/Focus/AgentHistoryView.swift:66` | Fixed |
| awd-16 | Low | Withdrawing your own team share clears everyone's contributions | `Surfaces/SharingWorkspaceView.swift:637` | Fixed |
| awd-21 | Low | Every celebration uses the same small text card | `Surfaces/RewardHUD.swift:23` | Open |
| awd-22 | Low | The pinned activities panel shows the same controls twice | `Surfaces/Focus/ActivityEditorPanel.swift:350` | Open |
| awd-5 | Low | "Awards never interrupt a session" sits in an app that pops up milestones during sessions | `Surfaces/Awards/AwardsView.swift:143` | Open |
| awd-8 | Low | Two charts of the same 14 days use different rules and can disagree | `Surfaces/Awards/AwardsView.swift:108` | Open |
| awd-9 | Low | The history strip draws "no record" and "zero credit" identically | `Surfaces/Awards/AwardHistoryStrip.swift:44` | Open |

### Settings and welcome tour

| ID | Severity | Finding | Where | Status |
|---|---|---|---|---|
| SET-07 | Medium | Searching for "notifications" finds nothing | `Surfaces/Settings/SettingsSearchEngine.swift:127` | Fixed |
| SET-01 | Medium | Clicking another category, app category or rule silently throws away an unsaved edit | `Surfaces/Settings/CategoriesView.swift:268` | Open |
| SET-02 | Medium | The tour says nothing counts until you say so, but automatic sessions are on by default | `Core/FirstRun.swift:312` | Open |
| SET-03 | Medium | The welcome is 24 cards and about 1,200 words | `Core/FirstRun.swift:282` | Open |
| SET-04 | Medium | Settings search embeds up to four whole settings pages under the results | `Surfaces/Settings/SettingsSearchResultsView.swift:46` | Open |
| SET-08 | Medium | Backups is one panel with nine buttons, raw file rows and hash jargon | `Surfaces/Settings/SettingsGroups+Backup.swift:11` | Open |
| SET-09 | Medium | "Recover to Empty Folder…" does not restore anything into Daybook | `Surfaces/Settings/SettingsGroups+Backup.swift:139` | Open |
| SET-10 | Medium | "Storage: Local only" ignores iCloud session sync on the same page | `Surfaces/Settings/SettingsGroups+Data.swift:11` | Open |
| SET-11 | Medium | The same explanation appears up to five times per setting | `Surfaces/Settings/SettingsGroups.swift:248` | Open |
| SET-14 | Medium | Daily goals are set in three places with different names | `Surfaces/Settings/SettingsGroups+Sessions.swift:17` | Open |
| SET-19 | Medium | Turning on Site signal greets a first-time user with a repair guide | `Surfaces/Settings/SettingsGroups+SiteSignal.swift:151` | Open |
| SET-29 | Medium | Automatic sessions details use engineering words | `Surfaces/Settings/SettingsGroups+Sessions.swift:91` | Open |
| SET-05 | Low | Search results for four Breaks panels lead nowhere while reminders are off | `Surfaces/Settings/SettingsGroups+Breaks.swift:12` | Open |
| SET-06 | Low | Search always offers two guessing switches though only one is ever on the page | `Surfaces/Settings/SettingsSearchCatalog.swift:198` | Open |
| SET-12 | Low | Away uses four separate menus and a warning paragraph for what is one time scale | `Surfaces/Settings/SettingsGroups.swift:192` | Open |
| SET-13 | Low | Break and Pomodoro rhythms are described in sentences instead of drawn | `Surfaces/Settings/SettingsGroups+Breaks.swift:118` | Open |
| SET-15 | Low | Goal rows call app categories "activities" | `Surfaces/Settings/DailyGoalsPanel.swift:37` | Open |
| SET-16 | Low | Menu bar settings are spread over three pages | `Surfaces/Settings/SettingsGroups.swift:63` | Open |
| SET-17 | Low | Sixteen pages under overlapping group names | `Surfaces/Settings/SettingsSidebar.swift:35` | Open |
| SET-18 | Low | Two near-identical category systems whose editors open in different places | `Surfaces/Settings/CategoriesView.swift:216` | Open |
| SET-20 | Low | Site signal is managed on two pages under jargon names | `Surfaces/Settings/PermissionsChecklistView.swift:188` | Open |
| SET-21 | Low | Shortcut text is fixed though shortcuts can be changed | `Core/FirstRun.swift:462` | Open |
| SET-22 | Low | The keys card lists 11 shortcuts in two paragraphs | `Core/FirstRun.swift:461` | Open |
| SET-23 | Low | The gear card reads the Settings sidebar aloud | `Core/FirstRun.swift:436` | Open |
| SET-24 | Low | Hand off is one feature under three names, with rules in dense prose | `Surfaces/Settings/SettingsGroups+Labs.swift:19` | Open |
| SET-25 | Low | AI tools page shows an old workaround and manual setup even with the feature off | `Surfaces/Settings/SettingsGroups+Agents.swift:267` | Open |
| SET-26 | Low | The search field says "Search Daybook" but only searches settings | `Surfaces/Settings/SettingsView+Chrome.swift:61` | Open |
| SET-27 | Low | While searching, the sidebar highlights a page that is not on screen | `Surfaces/Settings/SettingsView.swift:168` | Open |
| SET-28 | Low | The Session categories info mark opens ten entries at once | `Surfaces/Settings/SettingsHelpText.swift:252` | Open |
| SET-30 | Low | A block of prose sits among the session settings as if it were one | `Surfaces/Settings/SettingsGroups+Sessions.swift:54` | Open |
| SET-31 | Low | Privacy Policy and Support buttons appear on two pages | `Surfaces/Settings/SettingsGroups+Data.swift:25` | Open |
| SET-32 | Low | Restore Defaults messages name internal features | `Surfaces/Settings/SettingsSidebar.swift:226` | Open |
| SET-33 | Low | Settings pages have no colour, though each page already has a tested hue | `Surfaces/Settings/SettingsPageIcon.swift:5` | Open |
| SET-34 | Low | Several pages repeat the page title as the panel title | `Surfaces/Settings/SettingsGroups.swift:129` | Open |

### Menu-bar panel, Ask and shared design

| ID | Severity | Finding | Where | Status |
|---|---|---|---|---|
| PD-01 | Medium | The menu-bar panel never shows the overall daily focus goal | `Surfaces/Popover/HeroCard.swift:16` | Open |
| PD-02 | Medium | Ask answers are only sentences, even when the lookup holds figures | `Surfaces/Ask/AskTurnView.swift:127` | Open |
| PD-05 | Medium | Ask pulls the reader to the bottom on every streamed character | `Surfaces/Ask/AskChatView.swift:114` | Open |
| PD-06 | Medium | Choosing a Pomodoro preset starts the timer at once | `Surfaces/Popover/PopoverPomodoroSection.swift:356` | Open |
| PD-04 | Low | Shift-Return in Ask always adds the new line at the end of the question | `Surfaces/Ask/AskChatView.swift:222` | Fixed |
| PD-03 | Low | Rail tiles and popover blocks use different card systems, and arrange mode only adds a dashed line | `Surfaces/Story/StoryRail.swift:264` | Open |
| PD-07 | Low | The same goal looks different in the panel and in the rail | `Surfaces/Popover/PopoverGoalsCard.swift:70` | Open |
| PD-08 | Low | Deep work is blue in some places and indigo in others | `Design/StoryStyle.swift:99` | Open |
| PD-09 | Low | Pale category colours are used raw for small icons and thin bars in Light mode | `Surfaces/Popover/PopoverGoalsCard.swift:48` | Open |
| PD-10 | Low | OLED mode paints almost every category the same white | `Design/DesignTokens.swift:290` | Open |
| PD-11 | Low | The break row sits loose between cards | `Surfaces/Popover/PopoverView.swift:122` | Open |
| PD-12 | Low | Bottom-of-page entries are bare disclosure rows with no summary | `Design/Components/StoryDisclosure.swift:11` | Open |
| PD-13 | Low | Warnings and errors have about six different looks | `Surfaces/Popover/PopoverView.swift:93` | Open |
| PD-14 | Low | The circled i opens a popover in most places and unfolds text on Insights | `Surfaces/Insights/InsightSection.swift:57` | Open |
| PD-15 | Low | When idle, continue rows show only a duration and start a session on click | `Surfaces/Focus/FocusContinuations.swift:121` | Open |
| PD-16 | Low | The Pomodoro ring empties while the bar it opens fills | `Surfaces/Popover/PopoverPomodoroSection.swift:318` | Open |
| PD-17 | Low | Buttons with the same job differ in shape, fill and press movement | `Design/Components/Components.swift:45` | Open |
| PD-18 | Low | Dismiss has the same weight as Apply in Ask | `Surfaces/Ask/AskTurnView.swift:353` | Open |
| PD-19 | Low | Reasons for disabled Ask buttons are attached where macOS does not show them (plausible, not proved) | `Surfaces/Ask/AskChatView.swift:201` | Open |
| PD-20 | Low | A long goals list pushes Switch to down the panel | `Surfaces/Popover/PopoverGoalsCard.swift:20` | Open |
| PD-21 | Low | Ask cannot be opened from the menu-bar panel | `Surfaces/Popover/PopoverFooter.swift:35` | Open |
| PD-22 | Low | The plain-language figure explanations are built but no screen uses them | `Design/Components/InfoTip.swift:187` | Open |

### Found by the completeness pass

| ID | Severity | Finding | Where | Status |
|---|---|---|---|---|
| CMP-02 | High | "Open Daybook" in the menu-bar panel closes whatever sheet is open in the window | `App/MainWindowModel.swift:599` | Fixed |
| CMP-01 | Medium | Calendar says "nothing recorded" on days that have focus sessions | `Surfaces/Dashboard/DayPickerCalendar.swift:366` | Fixed |
| CMP-03 | Medium | After a weekend or days off, no recap of the last worked day is offered | `App/SessionStore+Notes.swift:197` | Open |
| CMP-04 | Medium | The global shortcut starts and stops sessions with no on-screen confirmation | `App/AppCoordinator.swift:521` | Open |
| CMP-05 | Medium | During a break or Step Away, the global shortcut ends the whole session | `App/SessionStore+Actions.swift:13` | Open |
| CMP-06 | Medium | Two celebration cards give different totals for "today" | `Core/RewardEngine.swift:84` | Open |
| CMP-07 | Medium | Changing the daily goal rewrites past calendar ticks and yesterday's "Perfect day" | `Surfaces/Main/StoryChromeBar.swift:266` | Open |
| CMP-08 | Medium | The date picker is a grid of tiny figures where a shaded month would read at a glance | `Surfaces/Dashboard/DayPickerCalendar.swift:305` | Open |
| CMP-09 | Medium | Dates from earlier years are shown without the year | `Surfaces/ProjectHistoryView.swift:639` | Open |
| CMP-10 | Low | A session the app ends by itself is not announced, although one it starts is | `App/AppCoordinator.swift:411` | Open |
