# Daybook audit fixes, 30 December 2026

These are the acceptance criteria for the 31 issues found against the 1.20.0 source tree. Numbers in the last column refer to the direct-download self-checks. Some checks exercise multiple steps of a single journey. The App Store build omits external adapters, so its numbering differs.

## 1. History, recovery and sync

| Finding | What should happen | Regression coverage |
| --- | --- | --- |
| 01 | A missing archive preserves a single saved note through restarts. A first running session and an intentionally emptied history stay usable. | 2831–2833 |
| 02 | Both preview and Send refuse a partial history. Sending notes also requires readable notes and no outstanding damaged journal. The previous export remains intact. | 2806 |
| 03 | If a history or app-use recovery source cannot be inspected, the whole batch stays available for retry. Inspected originals remain in the recovery folder. | 2834–2836 |
| 04 | Cleanup checks the actual records in each backup before moving anything. A small but wrong manifest count cannot demote the fullest backup. | 2837 and the existing backup count cases |
| 05 | A synced deletion survives a later import. When Undo expires, old names and notes are cleared through the same journal as local deletions. | 2808 |
| 06 | Failed writes to sync decisions keep a replayable receipt. Undo restores the conflict choices available before Keep Both. | 2807–2808 |
| 07 | A category move and its redundant name clear save as one edit per session. The batch stops at the first failure and reports the actual changes. Undo preserves newer rule edits. | 2809–2812 |

## 2. Time and continuity

| Finding | What should happen | Regression coverage |
| --- | --- | --- |
| 08 | Returning from idle into a break app starts one dwell check, including after deferred activation. | 2813 |
| 09 | An automatic pause keeps its original cutoff and deadline across resets, quit and failed saves. A manual pause has no automatic deadline. | 2819–2821 |
| 10 | Relaunching behind a lock preserves the beginning of a continuous absence and its one-hour limit. | 2814 |
| 11 | A completed break keeps fractional-second precision, including on retry. | 2815 |
| 12 | Away uses the same departure context after a restart. Turning off app recording clears that context. | 2816–2817 |
| 13 | Interrupted credit restores timed pauses and the closed-app gap on the correct days. | 2818 |

## 3. Agents, Ask and reports

| Finding | What should happen | Regression coverage |
| --- | --- | --- |
| 14 | Disconnect, disable and quit save work through the last reliable observation once, marking an uncertain ending. | 2822–2823 |
| 15 | Silent work and approval requests expire even when app recording is off. The idle timer then sleeps. | 2824 |
| 16 | The custom helper forwards each bounded JSON line before the next read and isolates malformed events. | Python helper tests and the Swift adapter fixtures |
| 17 | OpenCode forwards flat and nested approval IDs. Parallel approvals resolve independently and shutdown closes the remaining sessions. | Node plugin tests and 2825 |
| 18 | Ask resolves the app before measuring the period. Code can have zero minutes when Xcode was active. Ambiguous names prompt for a choice. | 2838–2839 |
| 19 | Ask checks the Dock and menu bar choices together before applying or undoing a change. | 2840 |
| 20 | Live and saved period quality agree across midnight, month and week boundaries and the repeated hour. | 2826–2827 |
| 21 | History explicitly compares focused days with today's category targets. Individual days retain their recorded outcomes, including retired goals and days off. | 2828 |
| 22 | Reports use each contributing stretch's dated focus rule and show the amount credited in mixed sessions. | 2830 |
| 23 | The filing notice states the current category without denying existing app or rule credit. | 2829 |

## 4. Visible controls and timeline

| Finding | What should happen | Regression coverage |
| --- | --- | --- |
| 24 | The clock, task, category, Pause or Resume and Stop stay readable. Secondary actions move into More when space is tight. | 1910 at normal and enlarged text sizes |
| 25 | Gaps identify missing Mac activity. Overlapping agent work uses the measured intervals. The breakdown explains shared time and goal credit. | 2721–2727 and the Story agent scene |
| 26 | All four Away answers show the affected time and what happens to the task. The targets, keyboard order, Later button and text entry remain usable. | 184 and 372–373 |
| 27 | An unsaved answer appears beside the timer and above the choices. Retry keeps the entry and the unrelated recording notice yields. | 184, 371 and the failed-answer scenes |

Adjacent completed Claude Code runs outside a session share a Coding card. Expanding it reveals the intervals. Intervening events and outstanding approvals retain their place. Power indicators use the trailing column.

## 5. Performance and release checks

| Finding | What should happen | Regression coverage |
| --- | --- | --- |
| 28 | History reuses month measurements, positions day buttons directly and draws outlines only where visible. Reopening keeps selection, keyboard focus and totals. | 2768–2770, 2842–2843 and the interaction profile |
| 29 | Day Review skips hidden correction lookups. Other callers can still request the offers. | 2841 and the note, typing and completion profile |
| 30 | Away checks measure visible captions and native targets. Reopened Settings forms show the original editable draft text. Async checks wait for observable progress and preserve operation deadlines, including the hovered finish card and queued medal. | 184, 608–609, 700, 712, 856, 864, 872, 1023, 2368 and 2773 |
| 31 | CI exercises the shipping adapters, History interactions and normal and enlarged recovery scenes. Shared code changes trigger App Store checks. Interface changes also trigger the shipping SDK workflow. | Check, App Store build and Release build workflows |

### Repeating the checks

On a Mac, run these commands from the project root. They use synthetic inputs and leave the installed app alone.

```sh
python3 scripts/test-agent-hook.py
node --test scripts/test-opencode.mjs
./build.sh --quick
binary=.build/quick-app/Daybook.app/Contents/MacOS/Daybook
"$binary" --history-performance --selftest --history-trials 2 --history-day-review
./build.sh --check
./build.sh --mas --quick
./build.sh --release --check
```

For performance comparisons use the same machine, build options and fixtures. The extended profile accepts 30 trials and reports median, maximum and p95 times. Each trial opens a new store, then reopens History with that store. Filesystem caches may stay warm. Timing includes the offscreen host layout and event processing.

### Hands-on release checks

- On macOS 14 and the current shipping OS, test the minimum window, popover and enlarged text using keyboard and VoiceOver. Confirm the task and category, announced consequences, a single failed-save announcement and a reachable Retry.
- Use two disposable accounts and a private test folder for delayed file propagation, an interrupted send, Apply, Undo and restart. Compare the original exports and reopened records.
- Exercise real lock, sleep, wake, charger changes and agent disconnection. Compare the timeline with a written record of the observed intervals. Measure idle energy on the oldest supported hardware.
