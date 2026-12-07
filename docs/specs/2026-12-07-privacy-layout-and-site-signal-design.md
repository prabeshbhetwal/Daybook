# Privacy layout, onboarding Accessibility setup, and macOS 27 Site Signal activation

Status: approved, 7 December 2026.

## Why

1. **Unreadable Privacy disclosure:** In Settings › Privacy & Data, *"What is stored, and what leaves this Mac"* renders `SettingsPrivacyDisclosure.current.storageDetail` as a single 18-line paragraph mixing local storage, automatic learning files, network traffic, and Site Signal rules. Users cannot scan what stays on their Mac versus what leaves it.
2. **Site Signal is built but locked:** Phase D's Site Signal (`AXSiteAddressReader`, `SiteSignalReader`, `SiteKindTable`, `SiteSignalConsentSheet`, beat/goal/AI wiring) is already implemented and tested, yet every Mac — including macOS 27.3 — displays *"Not yet available on this version of macOS"* because `SignalGate.passing` is still empty pending the live hardware probe.
3. **Onboarding and Permissions gap:** Onboarding and Settings › General now share a live optional `PermissionsChecklistView` (Input Monitoring, Microphone, Speech Recognition, Open at Login). Once Site Signal is enabled on macOS 27, users should be able to discover, set up, and troubleshoot its optional Accessibility permission in that same checklist — without ever bypassing Daybook's browser-selection consent sheet.

## Goals, non-goals, and anti-goals

### Goals

- Reorganise **Privacy → What is stored, and what leaves this Mac** into four clearly titled, bulleted sections backed by one structured source of truth (`SettingsPrivacyDisclosure`).
- Polish the **Site signal** panel so *"What Daybook can see now"* scans cleanly at a glance and Accessibility troubleshooting provides the same step-by-step stale-grant repair guidance as Input Monitoring.
- Add optional **Accessibility (Browser site signal)** setup and live status to `PermissionsChecklistView` in both Onboarding and Settings › General, always routed through `SiteSignalConsentSheet`.
- Verify Site Signal on macOS 27.3 (`MacBookPro18,3`) using the existing probe (`scripts/site-signal-probe/main.swift`) across Safari, Google Chrome, and Dia, commit the timing report, open `SignalGate.passing` for macOS `27`, and complete the required scoped security re-review.

### Non-goals

- Changing how `AXSiteAddressReader`, `SiteSignalReader`, `SiteKind`, or `SiteKindTable` parse domains or filter sensitive sites (tuning `readTimeout`/`readDeadline` per the probe protocol or restricting `SignalGate` to verified browsers is in scope if the probe requires it).
- Enabling `SignalGate` on macOS major versions — or unverified browsers if a partial pass occurs — without a committed passing probe report.
- Auto-prompting macOS Accessibility on launch or without explicit browser selection.

### Anti-goals

- Dropping or weakening any existing privacy disclosure claim, or allowing the structured UI and `storageDetail` string to drift apart.
- Displaying a broken or unclickable Accessibility row in Onboarding/Settings on unprobed macOS versions where `SignalGate` is off.
- Showing warning/amber status in the Permissions summary merely because a user left optional Site Signal turned off, or trapping a user in `.awaitingPermission` with no way to withdraw consent from the checklist.
- Enabling any browser on macOS 27 that fails a pass criterion (accuracy < 19/20, p95 ≥ 250 ms, healthy max > 600 ms, wrong kind returned, or hung browser failing to produce two consecutive timeouts).

## Approaches considered

| Approach | Summary | Trade-offs | Decision |
| :--- | :--- | :--- | :--- |
| **Option A — Optional Accessibility row in Onboarding + Settings Permissions (via Consent Sheet)** | Add `.accessibility` to `DaybookPermission` / `PermissionsChecklistView` whenever `SignalGate` is open for the running macOS. Clicking **Set Up…** opens `SiteSignalConsentSheet` (browser selection + consent text) before macOS Accessibility is requested. Shows stale-entry repair guidance when consented but untrusted. | Adds a 5th row to Onboarding's scrollable permissions checklist and mentions Accessibility upfront, but keeps every optional macOS grant discoverable and repairable in one place while preserving strict consent-first opt-in. | **Chosen by owner** |
| **Option B — Settings › Privacy & Data only** | Keep Accessibility out of Onboarding entirely; users only discover and enable Site Signal in Settings › Privacy & Data. | Quieter first launch, but makes Site Signal easy to miss and splits macOS permission troubleshooting across two Settings pages. | Rejected |

## Constraints and invariants

- **Layer direction:** `Core → App → Design/Surfaces` strictly. `Sources/Core` remains UI-free (`build.sh` typechecks `Sources/Core` standalone).
- **Interface zoom:** Every layout dimension in `App`, `Design`, and `Surfaces` uses design tokens (`Tokens.Space`, `Tokens.Typography`, `Tokens.Radius`) or `.zoomed`; fixed hairlines carry `// zoom: fixed`.
- **Consent before OS prompt:** Accessibility must never be requested via `AXIsProcessTrustedWithOptions` from Onboarding or Settings › General without first passing through `SiteSignalConsentSheet` and confirming at least one browser.
- **Disclosure continuity:** All existing self-check assertions in `SelfTest+SettingsSurfaces.swift` and `SiteSignalSurfaceChecks.swift`, plus `SiteSignalConstants.consentText` and `SiteSignalConstants.rememberDisclosure`, must remain truthful and passing.
- **Headless self-checks:** No real TCC queries, Accessibility prompts, or System Settings launches during `--selftest`; every OS boundary stays closure-injected.
- **Live-data safety & release rules:** Never modify `~/Library/Application Support/Daybook/`, `com.prabesh.daybook`, or `/Applications/Daybook.app`. Work on a feature branch and merge via PR after `./build.sh --check` (plus timezone checks) and `./build.sh --release --check`.

## Design

### 1. Privacy panel readability (`Settings › Privacy & Data`)

#### Single-source disclosure model (`Sources/App/SettingsModel.swift`, `SettingsPrivacyDisclosure+Sessions.swift`, `SettingsModel+SiteSignal.swift`)

Add structured presentation types on `SettingsPrivacyDisclosure`:

```swift
struct PrivacyDisclosureItem: Equatable {
    let lead: String?
    let text: String
}

struct PrivacyDisclosureSection: Identifiable, Equatable {
    let id: String
    let title: String
    let subtitle: String?
    let items: [PrivacyDisclosureItem]
}
```

Expose `var sections: [PrivacyDisclosureSection]` with four ordered groups:

1. **Stored on this Mac**
   - *App use:* `App-usage monitoring does not capture text in other apps. It stores app names, bundle identifiers and activity times locally.`
   - *Sessions:* `Session names, intent and notes entered into Daybook are stored locally, with the power source, battery level, charging state and charger wattage seen during each session.`
   - *Session origin:* `Each session also records how it began (started by you, by an Activity Rule or by Daybook), where its category came from (you, a rule, a choice you made before or Daybook's own default) and whether Daybook chose its name.`
2. **Learning & automatic files**
   - *Category learning:* `When you file a finished session under another category, Daybook keeps a small file, corrections.json, with only a pattern fingerprint of that kind of session (its share of time by activity and the two apps with the most time), category names, counts and dates. It is used only to suggest a category, including for the second half of a session that Daybook splits itself. A choice you have not made again for 90 days stops being suggested and is dropped from the file. Backups include the sessions and this file.`
   - *Splits & merges:* `Splitting a session or merging it back never changes the time you worked; a part Daybook cannot place is filed as Unsorted, which does not count toward your goals.`
   - *Outside watching:* `With automatic sessions on, watching or listening for 10 minutes or more outside a session is kept in leisure.json (the app and the times only) and shown on the timeline; it never counts as focus or as a break, and backups include it.`
3. **What can leave this Mac** *(subtitle: "Three things only")*
   - *iCloud Drive backups:* `Backups kept in iCloud Drive, which iCloud uploads to your own account on the schedule set under Backups.`
   - *Update check:* `Asks GitHub for the latest version and sends the app's own.`
   - *Dictation:* `Uses Apple's speech recognition and may send the audio to Apple when this Mac cannot recognise your language itself.`
4. **Site signal** *(subtitle: "Optional, off by default")*
   - *Front tab only:* `The site signal is off unless you turn it on; it then reads the address of the front tab in the apps you confirm, keeps only the kind of site, discards the address, and never reads page titles or page content.`
   - *Remember sites:* `Keeps a site's name only when you add it under Remember sites, never one Daybook knows as banking, health, government, sign-in or adult.`

Derive `storageDetail` directly from `sections` (joining item texts in order) so the rendered sections and `storageDetail` can never diverge, while keeping every existing assertion in `SelfTest+SettingsSurfaces` and `SiteSignalSurfaceChecks` green without weakening any test.

#### SwiftUI layout (`Sources/Surfaces/Settings/SettingsGroups+Data.swift`)

Replace the single `explanation(SettingsPrivacyDisclosure.current.storageDetail)` inside `DisclosureGroup("What is stored, and what leaves this Mac")` with a dedicated `PrivacyDisclosureView`:

- Inset well (`StoryStyle.well`, `RoundedRectangle(cornerRadius: Tokens.Radius.nested)`).
- Four vertically stacked sections separated by subtle hairline dividers.
- Each section shows its title (`Tokens.Typography.label`, primary ink) with an optional muted subtitle (`Tokens.Typography.micro`, `StoryStyle.supportingInk`).
- Each item renders as a crisp bullet row with an optional medium-weight lead-in (`lead:`) followed by supporting-ink body text (`fixedSize(horizontal: false, vertical: true)`).

#### Site Signal panel polish (`Sources/Surfaces/Settings/SettingsGroups+SiteSignal.swift`)

- When `model.state == .awaitingPermission`, show the existing `Open Accessibility Settings` row plus a concise collapsible/inline **How to fix Accessibility** box (`AccessibilityFixBox`, sharing the numbered stale-entry repair structure of `InputMonitoringFixBox`) so users whose Accessibility grant goes stale after a Sparkle update can recover immediately.
- In *"What Daybook can see now"*, show each tier's `On` / `Off` status as a small pill (`StoryStyle.successInk` for `On`, `StoryStyle.supportingInk` for `Off`, matching `PermissionsChecklistView`'s status pills) with clean spacing so active capabilities read at a glance.

---

### 2. Optional Accessibility row in Onboarding & Settings Permissions (Option A)

#### Core model (`Sources/Core/Permissions.swift`)

- Add `case accessibility` to `DaybookPermission` (ordered after `.inputMonitoring`, before `.microphone`).
  - `title`: `"Accessibility"`
  - `feature`: `"Browser site signal"`
  - `purpose`: `"Reads only the kind of site in the front tab of confirmed browsers and discards the address immediately. Never reads page titles or content."`
  - `settingsPath`: `"System Settings › Privacy & Security › Accessibility"`
  - `settingsURLString`: `"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"`
  - `fixSteps`: 4-step stale-grant repair (open Accessibility, remove old Daybook entry with `−`, click `+` and add `/Applications/Daybook.app`, quit and reopen Daybook).
- Update `DaybookPermissions`:
  - `visiblePermissions(siteSignalAvailable: Bool) -> [DaybookPermission]`: returns all cases when `siteSignalAvailable` is `true`; omits `.accessibility` when `false` (unprobed macOS majors).
  - `accessibilityNeedsAttention(siteSignalState: SiteSignalState) -> Bool`: returns `true` **only** for `.awaitingPermission`.
  - Update `summary(...)` to inspect `visiblePermissions`, call out Accessibility attention if consented and awaiting permission (after Input Monitoring priority or combined cleanly), and never warn when Site Signal is `.off` or `.unavailable`.

#### App model & environment wiring (`Sources/App/PermissionsModel.swift`, `AppCoordinator.swift`, `DaybookApp.swift`)

- Inject `siteSignalState: () -> SiteSignalState` into `PermissionsModel` (defaulting to `{ .unavailable }` in `PermissionsModel.preview`, and `{ [weak siteSignal] in siteSignal?.state ?? .unavailable }` in `PermissionsModel.live`).
- Map `siteSignalState()` to `.accessibility`'s `PermissionStatus` during `refresh()`:
  - `.on` → `.granted` (`"Allowed"`)
  - `.awaitingPermission` → `.needsApproval` (`"Needs approval"`)
  - `.off` → `.notEnabled` (`"Off"`)
  - `.unavailable` → excluded via `visiblePermissions`
- Expose `visiblePermissions`, `siteSignalState`, `accessibilityNeedsAttention`, and `showsAccessibilityFixGuide` (`siteSignalState == .awaitingPermission`) on `PermissionsModel`.
- `PermissionsModel.request(.accessibility)` never calls `AXIsProcessTrustedWithOptions` directly: when `.awaitingPermission`, it opens Accessibility System Settings; initial setup goes exclusively through `SiteSignalModel` (`siteSignal.isOn = true` → `SiteSignalConsentSheet`).
- In `AppCoordinator.swift`, `siteSignal.onSignalConfigurationChanged` calls both `store.clearOpenSiteSignal()` and `permissions.refresh()`.
- In `DaybookApp.swift`, attach `.environment(\.siteSignal, coordinator.siteSignal)` to the `Window("Daybook", id: "main")` scene so Onboarding's `PermissionsChecklistView` receives the live `SiteSignalModel`.

#### Surface behaviour (`Sources/Surfaces/Settings/PermissionsChecklistView.swift`)

- Observe `@Environment(\.siteSignal) private var siteSignal`.
- Refresh both `siteSignal.refreshTrust()` and `permissions.refresh()` on `.onAppear` and `NSApplication.didBecomeActiveNotification`, and refresh `permissions` whenever `siteSignal.trusted` or `siteSignal.isOn` changes.
- Render rows for `permissions.visiblePermissions`.
- For `.accessibility`:
  - When `siteSignal.state == .off`: trailing button reads **`Set Up…`**, which triggers `siteSignal.isOn = true` to present `SiteSignalConsentSheet(model: siteSignal)`.
  - When `siteSignal.state == .awaitingPermission`: trailing controls show **`Open Settings`** alongside a secondary **`Turn Off`** button (`siteSignal.isOn = false`), plus `AccessibilityFixBox` (inline in non-compact Settings or expandable via `"Not working? How to fix"` in compact onboarding). *(Designer call: ensures consent remains one-click revocable per Phase D R21 so a user who declines macOS's Accessibility prompt during Onboarding is never stuck with an un-dismissible amber warning.)*
  - When `siteSignal.state == .on`: shows `"Allowed"` pill (and in non-compact Settings › General, an optional `"Change Apps…"` button calling `siteSignal.changeApps()`).
- Attach `.sheet(...)` presenting `SiteSignalConsentSheet(model: siteSignal)` to `PermissionsChecklistView` (never simultaneously mounted with `SiteSignalPanel`, which lives on the Privacy & Data settings page).
- Update `SettingsSidebar.swift` search matching so `"Accessibility"` finds both **General** (Permissions) and **Privacy & Data** (Site signal) **only when Site Signal is available on the running macOS major** (`SignalGate.isOn(.siteKind, macOSMajor:)`), following the existing `ModelGate.modelAvailable` precedent (*"Search does not promise a preference that cannot be reached from the page it returns"*). Expose a testable `siteSignalAvailable` parameter on `SettingsSection.matching` so self-checks verify both gated-off and gated-on search deterministically. *(Designer call.)*

---

### 3. Live macOS 27 Site Signal probe & gate activation

Parts 1 and 2 can ship and verify cleanly independently of the probe (`SignalGate.passing = [:]` keeps `.accessibility` hidden until the gate opens). Part 3 follows `docs/debug/2026-11-19-site-signal-probe-steps.md` in its own commit once the probe runs on this Mac (`macOS 27.3`, `MacBookPro18,3`):

1. Compile `scripts/site-signal-probe/main.swift` to `$TMPDIR/site-signal-probe`.
2. Owner grants temporary Accessibility permission to Terminal and runs the probe on **public pages only** (no personal/banking/mail tabs in any window) for **Safari**, **Google Chrome**, and **Dia**:
   - YouTube public video (`--expect video`, 40 s / 20 reads)
   - `developer.apple.com` (`--expect documentation`, 40 s / 20 reads)
   - `github.com` (`--expect codeHost`, 40 s / 20 reads)
   - Heavy public web app, background tab check, and private window check
   - Hung browser check (`kill -STOP` / `kill -CONT` for 20 s) verifying `two consecutive timeouts: yes`
3. **Evaluation, tuning, and per-browser go/no-go rule (owner decision):**
   - Check pass criteria per browser: ≥ 19/20 right, p95 < 250 ms, longest healthy read ≤ 600 ms, zero wrong kinds, clean timeout on hung browser.
   - If healthy reads time out or p95 approaches 250 ms, tuning `readTimeout` / `readDeadline` in `Sources/Core/SiteSignalSettings.swift` (in a small separate commit, rebuilding and re-probing) is permitted per the probe guide.
   - **Full pass (all probed browsers pass):** open macOS `27` in `SignalGate.passing` directly.
   - **Partial pass (at least one primary browser passes, another fails):** open macOS `27` **only for the browsers that passed** by extending `SignalGate` to store passing browser bundle IDs per macOS major (restricting both `SiteSignalSettings.candidates` / `SiteSignalModel` browser selection and `SiteSignalReader` to verified browsers for that macOS major, with updated checks in `SiteSignalChecks`, `SiteSignalSurfaceChecks`, and `BeatArchiveChecks`). Failing browsers are recorded as failed in the report and are neither pre-ticked nor queried.
   - **Total fail (no probed browser passes):** record the report and leave `SignalGate.passing` closed for macOS `27`.
4. Remove Terminal's Accessibility grant and delete the probe binary and module cache.
5. Land the gate commit containing:
   - `docs/debug/2026-12-07-site-signal-probe.md` (kinds and timings only; no URLs or personal info)
   - `SignalGate` update for macOS `27` (macOS-major or per-verified-browser per step 3)
   - Updated check 7 (`signalsAreOffUntilAProbePasses`) in `Sources/Verification/BeatArchiveChecks.swift` (and any `SiteSignalChecks` updates if per-browser gating was needed)
6. Perform the required scoped security re-review of the live Site Signal path and run `./build.sh --check` (local TZ + `TZ=Europe/Berlin` + `TZ=UTC`) and `./build.sh --release --check`.

## What is left to the builder

- Exact padding, spacing, and visual styling of `PrivacyDisclosureView` and `AccessibilityFixBox` within Daybook's existing `Tokens` and `StoryStyle` system.
- Whether `AccessibilityFixBox` and `InputMonitoringFixBox` share a small generic `PermissionFixBox` view helper.
- Exact self-check suite placement (appending any new suites at the end of `registeredTests` in `SelfTest+Registry.swift`) and fixture helpers.
- Feature branch naming and PR splitting (keeping the probe report + `SignalGate` line in its own clean commit per the probe protocol).
