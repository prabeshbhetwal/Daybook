# Clarity and meaning: every screen answers its own question

Base: version 1.18.0. The timeline, the side panel and the overall look stay.
What changes is what each place is for, how much of it is read rather than
seen, and how quickly it responds.

## The rule for every screen

One place, one question. If a screen repeats a figure that is visible behind
it, the screen has no reason to exist.

| Place | Its one question |
|---|---|
| Today, timeline | What happened, in order? |
| Today, masthead | How is my day going, without reading? |
| Today, side panel | What does today add up to? |
| Day Review | What was different about this day, and what is still open? |
| Insights | What are my habits, over weeks? |
| History › Timeline, Projects, Agents | What happened before: by date, by project, by agent? |
| Awards | What have I achieved? |

Shared rules: a picture first, then one short line, then detail on request. No
paragraph where a mark will do. Every mark has a tooltip and a spoken label.
Colour never carries meaning alone. Nothing is claimed that the record does not
prove. Reduce Motion, Increase Contrast, dark, OLED and zooms 80 to 160% hold.
Australian English. Use the existing tokens, `StoryTile`, `railCard()`, `TimingBar`
and chart components before adding new ones.

## A. Today: masthead, morning and evening cards, Day Review

**Masthead ribbon.** The empty space between the date and its buttons holds one
slim ribbon, from the day's first activity to now: focus in category colours,
breaks and time away quiet, unrecorded time as a gap, and a thin second line
under it wherever an agent worked. Beside it, one pace mark (ahead, level or behind)
compares focus with the usual by this time of day, from `typicalByNow`; with too few
days recorded it is left out. No figure is printed: they are in the tooltip and
the spoken label. Clicking a segment opens and scrolls to that entry. It goes
when the window is too narrow, before the date or the buttons wrap. On a past
day it covers the whole day and compares with a usual day.

**The card at the top of the side panel** depends on the point of the day, not
a fixed name:

- *Yesterday*: from the first look in the morning until it is dismissed, or
  until the first two hours of focus today. A small picture of yesterday (its ribbon and
  goal ring), one line about what stood out, and Open Day Review for yesterday.
- *Best hours*: no longer a card. Its window is marked on the Time of day chart (the panel
  thread draws it).
- *Your day so far*: only in the evening (after the usual finishing time when it is
  known, otherwise 5 pm) and only when there is focus to look back on. One line and
  Open Day Review.
- Otherwise nothing. The words "Today’s briefing" and the second way into Insights go.

"Morning" is the local day turning over plus no focus yet, so 5 am with an empty
day shows yesterday and never claims anything about today.

**Day Review** (today or any past day; the button says Review Day). Uses the full
width of its sheet in two balanced columns at normal width and one when narrow; no empty right side. It shows
only what Today does not:

1. One headline sentence: the most notable true thing about the day (longest
   unbroken stretch in weeks, first goal met this week, a project finished, an unusually
   early start). Chosen by rules from the record, with no language model needed.
2. The day against a usual day: small paired bars for focus, longest unbroken stretch,
   app switches per hour, start and finish. Each says better, same or different in shape
   as well as colour. Too few days: say so once and leave the pairs out.
3. Where focus went against usual, by category, only the ones that moved.
4. You and your agents: your time, theirs, and both at once, when an agent worked.
5. What got done: accomplishments, notes and completed next steps, with a quick
   field to add one.
6. Still open: unanswered away time, unnamed sessions, next step. One row each, with its action
   in place.

The list of sessions and the list of top apps go: Today shows both.

## B. The side panel

- The heading's Arrange Cards becomes a pencil button with the tooltip and spoken label
  "Edit cards". In editing it becomes a tick, "Done", with Reset beside it.
- Editing keeps every card exactly as it looks. Cards are dragged where they stand, at their real and
  different heights; the others slide aside; the panel scrolls near an edge. Buttons inside cards are
  inactive while editing, a small grip shows on each card, and there is no list of titles.
  Keyboard, context menu and VoiceOver moves, Escape, and saving stay as they are.
- *Today's goals* detail: a ring with its parts, a legend with figures, then one bar per session,
  sorted by credit, in its category colour, with the uncredited part hatched. Explanations go
  behind an info mark. No row repeats "logged, credited, together" in words.
- *Top apps* detail: a strip of the day showing when the app was used, over focus sessions;
  hovering a mark says its times. Under it three figures (visits, longest visit, share in focus).
  The list of visits folds behind Show All Visits, which stays.
- *Time of day*: mark the usual best hours as a band when Insights has established them.
- *Focus streak*: days are identifiable on hover, and today reads as still open until earned.

## C. History's three views

- The toolbar's Projects and Agent History buttons go. History opens with a segmented control
  in its page: Timeline, Projects, Agents. Each is a full page in the window, not a sheet, and
  ⌘-menu commands open the same places. The back button and search keep working, and
  unsaved project text is never lost by moving between them.
- The Pomodoro mark is not in History's toolbar unless a round is running. On Today it keeps its place.
- *Projects* explains itself by its content: a grid of project cards (name, focus this week, a small bar per week, last worked on,
  agent time). New Project is a + button. With no projects, the page says in one sentence what a project does and
  offers ones found in repeated session names and connected tools' projects, each added with one click. Nothing is assigned
  without that click, and it can be undone. Opening a project shows its picture first, then sessions (which open),
  finished work and notes; entry fields open only on Add.
- *Agents* is a picture of when agents ran: for a day, lanes on an hour axis, you first and then one per agent
  tool, with overlap visible and waits marked; for a week or longer, a column per day split into you, both and agent.
  Three figures over it (agent time, at once with you, time agents waited for you). Selecting a block says what it was.
  The evidence words and limits go behind one info mark. The full list stays, folded and grouped by day.

## D. History is quick

Measure first, on a synthetic record at least as large as a heavy real one (700
sessions, 5 months, and 3 years; app visits in the tens of thousands), and find what a
scroll, a hover, an opened month and one live second cost. Fix the cause: redraws of
the whole tree for unrelated changes, work on the main thread, rows built far from view. State whether a database
would help, from those measurements. Storage changes only if they show loading or querying is the cause.

## E. Awards that feel earned

- Each award has its own medal: a distinct drawn shape and symbol, colour when earned, engraved outline before,
  with a progress ring and its target. The nearest one to earn leads the page.
- Tiers where one more level is meaningful (10, 50, 100, 250, 500, 1,000 hours). An award once earned
  is kept with its date, even if the goal is raised later.
- An earned medal opens large, with the story from the record: the day, the session, the length. It can be copied as an image.
- The moment: when an award or the day's goal is reached, one short, dignified celebration (the medal settles in, a soft
  haptic, one line saying what was done). Never during a session or a call: it waits for the next
  natural pause. Reduce Motion gets a fade. A setting turns it off. Once per award, ever.
- Hours become something: total focus is shown as a filled path towards the next tier, with "this week added 12h".

## F. Agents on the day's timeline

- A session an agent took part in carries a small mark for who worked: you, both, or agent, and a slim two-line strip in the open card
  showing when. It adapts: no agent, no mark.
- Agent work outside any session is its own quiet row on the spine, with the tool's icon, name and length, merged when runs are close.
  It never adds to focus figures beyond the existing agent goal rule.
- Waiting for you is marked where it happened.

## Not in this work

New features beyond these are listed separately for a decision. No release.
