# Daybook Settings Redesign (Tessera-Style Layout, Grouped IA & Hybrid Smart Search)

Date: 2026-12-07

## Intent & Goals

Redesign Daybook's Settings window so every preference is effortless to find, calm to scan, and visually aligned with Tessera's macOS System Settings aesthetic:

1. **Logical, focused sidebar organisation:** Eliminate the overloaded 9-panel General page and unify scattered AI/agent controls into a single **AI & Agents** page.
2. **Tessera visual craft:** Unified top bar with sidebar collapse button and centered `Search Daybook  ⌘F` pill, floating grouped sidebar with colour-coded icon tiles and pinned app version footer, rounded elevated detail container, hero page header (icon + title + subtitle), section headers with `(i)` info marks positioned cleanly above recessed grouped cards, footnotes outside/below cards, segmented controls for compact choices, and `Restore Defaults…` footer cards on configurable pages.
3. **Hybrid dynamic smart search:** Multi-token, prefix, typo-tolerant (fuzzy), and synonym-aware search (`⌘F`) that presents BOTH ranked instant-jump matches (keyboard-navigable with pulse-highlight on jump) AND matching live settings panels inline so switches can be toggled immediately without leaving search.
4. **Zero broken invariants:** Preserve every existing `SettingsSection` raw value and Ask/Permissions/App Categories deep-link, maintain >= 3:1 contrast on every sidebar/hero tile glyph in Light and Dark mode, honour Daybook zoom (`N.zoomed`) and `Tokens.Typography` rules, and keep all self-checks passing.

---

## Information Architecture (5 Groups · 17 Focused Pages)

### App
1. **General** (`gearshape`, grey) — *Startup, menu bar, Dock and confirmations.*
   - Panels: Menu bar, Dock and login · Confirmations · Getting started (Welcome Tour) · Restore Defaults
2. **Permissions** (`hand.raised`, blue) — *Optional macOS access for haptics, dictation and login.*
   - Panels: Permissions checklist
3. **Keyboard** (`command`, orange) — *Global shortcut and window keyboard commands.*
   - Panels: Global shortcut · Window shortcuts · Restore Defaults
4. **Haptics** (`waveform.path`, pink) — *Trackpad and MX Master 4 tactile feedback.*
   - Panels: Haptics (with segmented Strength / Style / Length + Try + Input Monitoring guide) · Restore Defaults

### Focus
5. **Sessions & Goals** (`target`, blue) — *Daily goals, streaks, pace and session behaviour.*
   - Panels: Goal · Daily goals & app limits · Starting and ending · Restore Defaults
6. **Categories** (`tag`, purple) — *Organise work types, colours and icons.*
   - Panels: Categories editor
7. **Automation** (`wand.and.stars`, teal) — *Start and pause sessions automatically from your apps.*
   - Panels: Automatic sessions · Activity rules · Restore Defaults
8. **App Categories** (`square.grid.2x2`, indigo) — *Choose what kind of work each Mac app belongs to.*
   - Panels: App categories browser & overrides
9. **Away** (`moon.zzz`, indigo) — *How Daybook handles idle pauses and time away.*
   - Panels: Stepping away · Restore Defaults
10. **Breaks** (`cup.and.saucer`, green) — *Break rhythms, weekday plans, overrides and reminders.*
    - Panels: Reminders · Weekday plan · Overrides · Working hours · Eyes and long stretches · When a break ends · Restore Defaults

### Intelligence
11. **AI & Agents** (`sparkles`, purple) — *AI coding tools, agent time rules and on-device AI.*
    - Panels: AI coding tools (one-click connect, Connected tools, Manual setup) · Apps working for you (agent quiet policy, unattended limit, notice apps working, legacy setup) · Ask Daybook (toolbar toggle, segmented Open Ask in) · On-device AI (Use on-device AI, Let AI assign categories to automatic sessions) · Restore Defaults

### Presentation
12. **Appearance** (`circle.lefthalf.filled`, teal) — *Theme, interface density and zoom level.*
    - Panels: Interface (segmented Appearance: System / Light / Dark; segmented Density: Comfortable / Compact; Zoom) · Restore Defaults
13. **Story & History** (`text.alignleft`, blue) — *Timestamps, entry details and card layout.*
    - Panels: Story · Restore Defaults

### Daybook
14. **Privacy & Data** (`lock.shield`, green) — *Recording, browser site signal, backups and local files.*
    - Panels: App use (Record app use) · Privacy storage & disclosure · Site signal · Backups · Data folder
15. **Updates** (`arrow.down.circle`, teal) — *Get new versions of Daybook.*
    - Panels: Last checked & Check Now card · Automatic updates card (Check automatically, segmented Frequency, When an update is found) · Restore Defaults
16. **Labs** (`flask`, yellow) — *Early features still being tried out.*
    - Panels: Labs notice · Hand off to agent
17. **About** (`info.circle`, red) — *Version, build and local diagnostics.*
    - Panels: Daybook identity header + Diagnostics (Version, Build, Recovery, Accuracy epoch)

---

## Visual Layout (Tessera Alignment)

- **Top chrome bar:** Hidden native titlebar (`SettingsWindow`), custom top bar with traffic-light clearance + sidebar collapse toggle button on the left, and a centered pill search box (`Search Daybook` + `⌘F` hint cap) in the middle.
- **Floating sidebar:** Soft rounded inset rail (`RoundedRectangle(cornerRadius: 12.zoomed)`) on the left, scrollable list of 5 compact groups with muted group labels, 22pt vivid colour-coded rounded-square icon tiles, subtle pill selection highlight, and a pinned Daybook icon + app name + version footer at the bottom. Collapsible smoothly via the top-bar toggle button.
- **Rounded detail canvas:** Elevated rounded surface card filling the right pane with generous inset padding, opening with a hero header (36pt rounded-square icon tile matching the sidebar page, bold title, 1-line subtitle, full-width hairline divider).
- **Grouped form cards (`SettingsGroupCard` / updated `SurfacePanel`):**
  - Section title + `(i)` info mark sit **outside and above** the grouped card (matching Tessera's `Automatic updates  (i)`), keeping the card interior strictly for clean control rows separated by hairline dividers.
  - Explanatory footnotes render **outside and below** the card in quiet supporting ink.
  - Short discrete pickers (2–4 options: Appearance, Density, Dock Icon, Update Frequency, Ask Placement, Haptic Strength/Style/Length) use native macOS segmented pickers.
  - Configurable pages end with a dedicated `Restore Defaults…` footer card behind a confirmation dialog that resets only that page's preferences (never touching user history, categories, or external agent configs without confirmation).

---

## Hybrid Dynamic Smart Search (`SettingsSearchEngine`)

- **Indexed catalogue:** Every control, panel, page, subtitle, help entry, and rich synonym set (e.g., `"dark mode"`, `"theme"`, `"light"`, `"font size"`, `"mouse"`, `"mx master"`, `"claude"`, `"opencode"`, `"codex"`, `"cursor"`, `"antigravity"`, `"icloud"`, `"pomodoro"`, `"hotkey"`, `"shortcut"`, `"break sound"`, `"handoff"`) is indexed with its exact target `SettingsPage`, `SettingsSection`, and `panelTitle`.
- **Scoring & matching:** Case-insensitive, punctuation-folded, multi-token matching (all tokens must match via substring, word-prefix, synonym, or Damerau-Levenshtein edit distance <= 1 for tokens >= 4 chars), ranked by exact title > prefix > control label > synonym > help body.
- **Hybrid results UI:**
  1. **Instant-jump hits (top card):** Up to 6 top ranked controls with page icon tile, control title, short detail, and page badge. Arrow keys + Return (or click) clear search, navigate directly to that page, scroll to the matching panel, and play a brief accent pulse highlight around the panel.
  2. **Live inline controls (below):** Renders the unique matching `SettingsGroups` sections right inside the search view so users can toggle switches or adjust values directly without leaving search.
  3. **Sidebar feedback:** Sidebar dynamically filters to matching pages with subtle match count badges; Escape or `×` clears search cleanly.
