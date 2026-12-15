# App Store Connect — Listing Metadata, Privacy Label & Screenshot Checklist

> **Scope:** Mac App Store (`Daybook-MAS`) edition ONLY.  
> Every line below has been audited to exclude Direct-Download-only features (zero mention of Sparkle, GitHub releases/installers, Logitech MX Master 4, Input Monitoring, Accessibility, Browser Site Signal, AI CLI hooks/adapters, or `nettop`).

---

## 1. Core App Store Connect Fields

| Field | Value | Limit / Notes |
|---|---|---|
| **App Name** | `Daybook` | 7 / 30 chars |
| **Subtitle** | `Honest Focus & Day Tracker` | 26 / 30 chars |
| **Primary Category** | `Productivity` | `public.app-category.productivity` |
| **Secondary Category** | `Utilities` | Optional |
| **Age Rating** | `4+` | No objectionable content, no web access, no UGC |
| **Price** | Free | Zero in-app purchases, zero subscriptions |
| **Copyright** | `© 2026 Prabesh Bhetwal` | Matches `NSHumanReadableCopyright` |
| **Support URL** | `https://prabeshbhetwal.github.io/Daybook/support` | Public HTTPS, zero `.dmg` links |
| **Privacy Policy URL** | `https://prabeshbhetwal.github.io/Daybook/privacy-policy` | Public HTTPS, Guideline 5.1.1(i) |
| **Export Compliance** | `ITSAppUsesNonExemptEncryption = false` | Standard Apple OS HTTPS/iCloud only |

---

## 2. Promotional Text (152 / 170 chars)

```text
Keep an honest record of your working day in the Mac menu bar. Track focus sessions, Pomodoro rounds, breaks, and goals — 100% locally, with zero accounts.
```

---

## 3. Keywords (98 / 100 chars)

```text
timer,pomodoro,time tracker,productivity,work log,breaks,menu bar,habits,journal,daily,goals,streak
```

*(98 characters including commas; zero overlap with words already indexed from App Name "Daybook" and Subtitle "Honest Focus & Day Tracker".)*

---

## 4. App Description (Mac App Store Edition)

```text
Daybook is a calm, native Mac app that lives in your menu bar and keeps an honest record of your working day.

Start a focus session (or let Daybook start one for you), work as usual, and Daybook counts only the time it has evidence for. When you step away, it pauses from your last touch and asks what the gap was instead of guessing. At the end of the day, it tells your day back to you as a clear chronological story: what you worked on, for how long, where your breaks landed, and what it could not measure.

Built for one person on one Mac — developers, writers, designers, students, and freelancers — without a timer to babysit, an account to create, or a cloud server holding your history.

HONEST FOCUS TRACKING
• Start, pause, step away, or stop focus sessions from the menu bar, the main window, or any app with a customisable global shortcut (Control-Option-Space, which automatically yields while VoiceOver is active).
• Declared focus sessions and observed foreground app use stay separate and clearly labelled — forgotten timers never quietly inflate your daily totals.
• Automatic idle pauses stop the clock from your last touch. Short absences fold away quietly; longer absences ask on your return whether the time was a Break, Work, Away, or a Fresh Start.
• Optional automatic sessions and custom Activity Rules can start focus sessions when you settle into your chosen apps — always with a clear notice and one-click Undo.

TODAY AS A STORY & COMPLETE HISTORY
• Today reads chronologically from top to bottom: active focus, finished sessions, breaks, sleep/lock gaps, and observed app use in their proper places.
• Open any session to inspect its category breakdown and collapsible chronological timeline tree, rename or recategorise individual stretches, split a session in two or merge it back, and undo any edit.
• Type or dictate session notes using built-in voice dictation.
• History unfolds from years to months, weeks, days, and sessions, with fast search (⌘F), Go to Date, best working hours, and period summaries.

POMODORO, BREAKS & GOALS
• Layer a backwards Pomodoro countdown (Classic 25/5, Extended 50/10, Sprint 15/3, or Custom) right onto your focus sessions or run it standalone, with flexible menu-bar layouts and round badges in your Story.
• Gentle break reminders timed from real typing and clicking, with weekday plans, temporary overrides, working hours, 20-minute eye-rest prompts, and a long-stretch guard.
• Set a daily focus goal plus up to eight custom goals and daily limits by session category, app category, or individual app — backed by streaks, pace comparisons, and earned Awards.
• Subtle Force Touch trackpad haptic cues for sessions, breaks, and milestones.

ON-DEVICE AI (MACOS 26+ ON APPLE SILICON)
• On eligible Apple Silicon Macs running macOS 26 or later with Apple Intelligence enabled, press ⌘K to open Ask Daybook and ask plain-language questions about your history and settings.
• Optional local review notes, unnamed-session name suggestions, automatic category suggestions, and natural-language History search assistance run strictly on-device — nothing leaves your Mac.
• Everything else works on macOS 14 or later without on-device AI.

PRIVATE BY DESIGN
• 100% local storage on your Mac. Zero accounts, zero analytics, zero telemetry, zero ads, and zero third-party SDKs.
• Uses standard public macOS APIs only — no keylogging, no screen capture, no window titles, and no browser URL capture.
• Optional scheduled or manual backups to your own iCloud Drive or any folder or external disk you choose.
```

---

## 5. App Privacy Nutrition Label (App Store Connect Questionnaire)

Select **"No, we do not collect data from this app"** → App Store displays **"Data Not Collected"**.

### Verification Breakdown

| Question / Category | Answer | Justification |
|---|---|---|
| **Do you or your third-party partners collect data from this app?** | **No** | Zero developer servers, zero analytics/crash SDKs, zero network endpoints contacted by Daybook. |
| **User Content (Session names, notes, dictated text)** | Not collected | Stored strictly locally in the user's sandboxed container (and optionally in the user's private iCloud Drive container if they enable backups). |
| **Audio Data (Dictation)** | Not collected by developer | Optional `AVAudioEngine` + `SFSpeechRecognizer` sets `requiresOnDeviceRecognition = true` where available; fallback transcription is handled directly by Apple's Speech framework under Apple's privacy policy, never sent to the developer. |
| **Usage Data / Diagnostics** | Not collected | Zero telemetry. "Copy Diagnostics" is a manual clipboard copy initiated only by the user. |
| **Identifiers / Contact Info / Financial Info / Location** | Not collected | No accounts, no login, no IAP, no location access. |
| **Tracking (App Tracking Transparency)** | None | Never tracks users across apps or websites. |

---

## 6. Mac App Store Screenshot Capture Checklist

Apple requires macOS screenshots in **16:10** aspect ratio at one of the accepted sizes:
- **Recommended (Retina):** `2880 × 1800 px` (PNG or JPEG, RGB, no alpha/transparency)
- **Standard alternative:** `1280 × 800 px` (or `1440 × 900 px` / `2560 × 1600 px`)

### Pre-Capture Hygiene Rules (MAS Compliance)
- Capture exclusively from a clean **`Daybook-MAS`** (`-DMAS_BUILD`) fixture/sandbox build — NEVER from `Daybook-Direct` or live personal history.
- Verify **zero** Direct-only items appear anywhere in frame:
  - No `AI coding tools`, `Needs your attention` badges, `Hand Off` buttons, or `Agent time` rows.
  - No `Site signal`, `Remember sites`, or website limits.
  - No `MX Master 4`, `Input Monitoring`, or `Accessibility` permission rows.
  - No `Updates`, `Check for Updates`, or `Experimental (Labs)` UI.
- Use clean, realistic Australian-English fixture data (e.g., *Deep work*, *Design review*, *Writing*, *Xcode*, *Notes*, *Safari*).

### Recommended Shot List (6 Screenshots, `2880 × 1800 px`)

| # | Shot | What to Show | Key MAS Value Prop |
|---|---|---|---|
| **1** | **Today's Story (Light Mode)** | Main window open on Today: one running or recent session expanded with its category proportion bar and chronological app tree, a mid-day break, a clean gap marker, and the right-hand Story Rail showing Daily Goal ring, Pomodoro tile, Top Apps, Rhythm, and Streak. | Core promise: honest chronological day story + goals at a glance. |
| **2** | **Menu Bar Popover + Live Pomodoro** | Clean desktop crop framing the top-right macOS menu bar showing the Daybook goal ring + Pomodoro countdown, with the popover open showing active focus session, Pause / Step Away / Stop, Pomodoro controls, and daily goals card. | Native menu-bar workflow without babysitting a timer. |
| **3** | **History Timeline (Dark Mode)** | Main window in Dark appearance on History (`⌘2`): year/month heatmap calendar, unfolded week/day cards, and the right-hand rail summarising category shares, best working hours, and period notes. | Multi-month perspective & native Dark Mode polish. |
| **4** | **Away Prompt Rehearsal** | Clean shot of the Away prompt card showing the four honest choices (*It Was a Break*, *I Was Working*, *I Was Away*, *Start Fresh*), optional break name field, and visible *Later* link. | Honest time accounting across interruptions and absences. |
| **5** | **Ask Daybook (`⌘K`) Side Panel** | Main window with Ask Daybook open beside Story/History answering a plain-language question (e.g. *"When do I focus best?"*) with clickable source chips and the *"On-device AI · nothing leaves this Mac"* provenance cue. *(Include macOS 26+ Apple Silicon footnote in caption if desired.)* | Private on-device AI intelligence over personal history. |
| **6** | **Settings — Appearance & Privacy** | Settings window (`⌘,`) showing the visual Appearance cards (System / Light / Dark + Comfortable / Compact) OR Privacy & Data showing *Local only*, *Backups (iCloud Drive / Choose Folder)*, and the clean MAS sidebar (with *About*, *On-Device AI*, *Haptics*, and *Permissions* free of Direct-only items). | Calm native macOS craftsmanship & verifiable local privacy. |
