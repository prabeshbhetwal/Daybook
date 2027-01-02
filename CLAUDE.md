# Daybook

> **AI Agents — start at [INDEX.md](INDEX.md)** for the latest project log, verified self-check status, intentional design rules not to break, and what is left to do.

A macOS menu-bar app that keeps focus sessions honest from foreground-app
evidence. Swift in the Swift 5 language mode (`-swift-version 5`), AppKit and
SwiftUI, deployment target macOS 14.0. There is no Xcode project and no
`Package.swift`: `build.sh` compiles every file under `Sources/` with `swiftc`
as one module.

## Commands

| Command | What it does |
|---|---|
| `./build.sh --check` | Build and run every self-check; never replaces the local app. Run before each commit. |
| `./build.sh --test` | The same, then replaces `Daybook.app`, relaunching it if it was running from this folder |
| `./build.sh --run` | Build, verify and relaunch the app |
| `./build.sh --install` | Like `--test`, but replaces the live app, `/Applications/Daybook.app`. For testing only; see below. |
| `FC_KEEP_SYMBOLS=1 ./build.sh` | Keep symbols for profiling with `sample` |
| `scripts/release.sh 1.2.0 [--dry-run]` | Publish a release installed copies update to (Sparkle; key in the Keychain, backed up as `docs/release-keys.md` says), with `Daybook.dmg` for new installs |
| `scripts/release.sh 1.2.0 --prebuilt [--dry-run]` | The same without compiling here: signs and publishes the app GitHub's Release build made from this `main` commit. Raise `APP_VERSION` and `APP_BUILD` in a pull request first. |

The installed app updates only from GitHub Releases: ship to `main`, then
release the next version with `scripts/release.sh` (hand-written notes:
`RELEASE_NOTES_FILE=docs/release-notes/<version>.md`, Markdown with headings,
bullets, numbered items and **bold**), only when asked, since
the repository is public. The app checks the feed on its schedule (weekly by
default, set in Settings › About & Updates) and from Check for Updates. Do
not put a local build in `/Applications`: the copy there is always a
published release.

- `build.sh` fails inside the Claude Bash sandbox at the `sips` icon step (it
  cannot write to the system temp folder). Run it with the sandbox disabled.
- Never launch the live app from a sandboxed shell. It cannot reach its
  preferences (unified log: `Couldn't write values … com.prabesh.daybook …
  Path not accessible`), so it runs with default settings and saves no
  session state there. Relaunch it from Finder if that happens.
- The same log line from every app at once means the user's `cfprefsd` has
  run out of file descriptors (`cfprefsd … Too many open files`), and no app
  on the Mac can save preferences until it restarts (`killall cfprefsd`).
  Self-test runs that opened hundreds of real preference domains each caused
  this on 9 October 2026; checks now keep preferences in `MemoryDefaults`.
- Compile-only check that works in the sandbox, about 100 s:
  `swiftc -typecheck -module-cache-path "$TMPDIR/mc" -swift-version 5 -parse-as-library -warnings-as-errors -target arm64-apple-macos14.0 -F .build/vendor/Sparkle-2.10.0 $(find Sources -name '*.swift')`
  (`-F` finds Sparkle once a build has fetched it; a worktree without
  `.build/vendor` can point at the main checkout's).
- A build that replaces the app holds `.build/promotion.lock`; a second build
  waits up to two minutes. Remove the lock only when no build is running.
- `codesign --verify --strict` fails on the promoted bundle in an
  iCloud-synced folder because Finder extended attributes come back. Plain
  `--verify` passes, and the staged candidate passes strict.

## Architecture

Core → App → Design/Surfaces, in one direction only; the README has the map.

- Core is UI-free: the session state machine, usage tracking, persistence
  formats and pure calculations. `build.sh` typechecks `Sources/Core` on its
  own beside the main compile, so a Core file that uses an App type fails the
  build; move the type into Core instead.
- App owns the macOS wiring and publishes read models. It is the only
  boundary for session actions, settings, refresh coalescing and navigation.
- Views never read storage or recalculate time. The one 1 Hz ticker lives in
  `SessionStore`; the UI adds no timers of its own.
- `SessionEngine` and `SessionStore` each span several files, so `build.sh`
  (`keep_internals`) enforces their privacy: a line outside
  `Sources/Core/SessionEngine*` or `Sources/App/SessionStore*` that touches a
  listed internal member fails the build. Add a method on the owner instead,
  and add any new internal member to its list.

## Self-checks

- The headless suite is `Sources/SelfTest.swift` plus `Sources/Verification/`.
  Use the `add-check` skill to add one.
- New suites go at the end of `registeredTests` in
  `Sources/Verification/SelfTest/SelfTest+Registry.swift`. A check's position
  is its number, and comments cite those numbers.
- Checks never touch live data: they use `TestClock`,
  `SelfTest.scratchDirectory()` and an in-memory preferences suite,
  `MemoryDefaults.suite(named: "fc-selftest-…")`. A real suite is a cfprefsd
  domain; `build.sh` fails on `UserDefaults(suiteName:)`.
- Write checks that hold in any time zone and region. Build fixture dates
  from the calendar the code under test uses, or hand that code the
  fixture's calendar and make sure it uses it throughout. `SelfTest.base` is
  9:13 am local in every zone; a fixed `Date(timeIntervalSince1970:)` is
  not, and lands near midnight somewhere. `TZ=Europe/Berlin
  ./build.sh --check` runs the suite in another zone (GitHub's runner is UTC).
- A fix comes with a check that fails on the old behaviour. Before committing
  a fix to persistence, settings, session state or time arithmetic, run the
  `fix-reviewer` agent on it.

## Runtime probes

A claim that something cannot happen needs a probe, not an argument. Probes
work in a fresh `mktemp -d` folder, never in the working tree and never on live
data, and report what they observed (`saved=false published=true`). For an
open-ended bug hunt over an area, use the `probe-hunter` agent.

- Core logic, about 20 s. Core compiles on its own, so drive it from a
  `main.swift`: `P="$(mktemp -d "$TMPDIR/fc-probe.XXXXXX")"`, write
  `"$P/main.swift"`, then
  `swiftc -module-cache-path "$TMPDIR/mc" -swift-version 5 -target arm64-apple-macos14.0 -o "$P/run" $(find Sources/Core -name '*.swift') "$P/main.swift" && "$P/run"`
- Anything above Core. `build.sh` reads only itself, `CHANGELOG.md`,
  `Daybook-Direct.entitlements`, `Sources/`, `Assets/` and `scripts/fetch-sparkle.sh`, so copy those:
  `T="$(mktemp -d "$TMPDIR/fc-tree.XXXXXX")"; rsync -a build.sh CHANGELOG.md Daybook-Direct.entitlements Sources Assets scripts "$T/"`.
  The copy fetches Sparkle once into its own `.build/vendor/` (15 MB, pinned
  checksum); copy `.build/vendor` across too to work offline.
  Add a temporary check or change in the copy and run `./build.sh --check`
  there with the sandbox disabled. The same copy serves a mutation test: put
  the old behaviour back and confirm the new check fails.
- Remove the folders when done.
- A probe that launches a built bundle registers it with macOS under the real
  bundle identifier. Never turn on Open at login in one: the login-item
  record then points at the temporary copy, and the real app's
  `SMAppService.mainApp.register()` fails with error 22 until
  `sudo sfltool resetbtm` and a restart. Before removing a launched bundle,
  run `lsregister -u` on it.

## Live data

`~/Library/Application Support/Daybook/` (`sessions.json`,
`app-usage.json`, `app-usage-journal.jsonl`, `session-metadata.json`,
`session-metadata-journal.jsonl`, `break-log.json`, `pomodoro-log.json`, `machine-events.jsonl`,
`ambient-power.json`, `correction-history.json`, `earned-awards.json`,
`earned-awards-recovery.json`, `beats/`) and the `com.prabesh.daybook` defaults domain are the
user's real history. `.claude/hooks/guard-live-data.py` blocks Claude from
changing them. `FC_LIVE_DATA_OK=1` in a command lets one through; use it only
when the user has asked for that exact change. After editing the guard, run
`python3 .claude/hooks/guard-live-data.py --check`.

Until October 2026 the app was called FocusContinuity
(`com.prabesh.focuscontinuity`, `Application Support/FocusContinuity`).
Apart from this note, `Sources/Core/NameMigration.swift` and the guard are the
only places that may use the old name. Launching a built Daybook (any run without `--selftest`,
`--gallery`, `--fixture-window` or `--snapshot`) quits a running
FocusContinuity, force-quitting it after 10 s, and moves the live data folder
to its new name, so launch one only when the user wants that to happen.

## Conventions

- Ship with the `ship` skill: it checks, commits in the style below, merges
  into `main` through a pull request that auto-merges once the required
  `check` passes, and updates the main checkout. Never push to `main`
  directly.
- Commit subject: one plain present-tense sentence stating what is now true
  for the user, e.g. "A relaunch no longer deletes the running session's power
  readings". No type prefixes. The body is wrapped prose: what changed and why.
  A subject for a change under `Sources/` or `Assets/` becomes a line in the
  public release notes every user reads in the update window, so write it for
  any user of the app: no personal names, no internal terms, no tooling.
- A length in `Sources/App`, `Sources/Design` or `Sources/Surfaces` is a design
  token or `N.zoomed` (`Sources/Design/Zoomed.swift`), so it follows the
  interface zoom; `build.sh` fails on a bare one. A deliberately fixed length (a
  hairline, the menu-bar item) carries `// zoom: fixed`.
- Edit Swift by exact text, never by line number. `.claude/hooks/swift-parse.sh`
  parses each Swift file Claude writes and reports a stray or missing brace.
- The repository is public: no secrets, personal data or machine-specific
  paths in commits.
- Documentation lives in `docs/specs/`, `docs/plans/`, `docs/reviews/`,
  `docs/debug/` (dated reports), `docs/design/` and `docs/screenshots/`.
  Preserve recorded evidence rather than rewriting it.
- Code questions go to CodeGraph (`.codegraph/`), and architecture and docs
  questions to `graphify-out/GRAPH_REPORT.md`. Do not use code-review-graph
  in this repository.
- Local only, ignored by git: `graphify-out/`, `.codegraph/`,
  `.code-review-graph/`, `research/`, `_trash/`, and everything in `.claude/`
  except `settings.json`, `hooks/`, `skills/` and `agents/`.

## Apple documentation

The `apple-docs` MCP server (`.mcp.json`) reads Apple's current documentation,
which is newer than model training. Use `search_framework_symbols` (for
example framework `swiftui`, `namePattern` `*numeric*`) and
`get_apple_doc_content` with a documentation URL. `search_apple_docs` returns
no results as of version 1.0.26.
