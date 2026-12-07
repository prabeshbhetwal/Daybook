# Site signal probe (8 December 2026)

macOS: 27.3 (26C5056a), MacBookPro18,3
Constants: readTimeout 0.5 s, readDeadline 1.0 s, maxElements 400, maxDepth 12

| Browser (version) | Page | Reads | Right | Successes | p50 ms | p95 ms | Longest ms | Two timeouts in a row |
|---|---|---|---|---|---|---|---|---|
| Safari (27.3 / 22626.1.17.11.5) | video | 7 | 7 | 7 | 34 | 834* | 834* | no |
| Safari (27.3 / 22626.1.17.11.5) | documentation (video in background tab) | 5 | 4 | 4 | 16 | 124 | 124 | no |
| Dia (1.60.1 / 92169) | video | 7 | 6 | 6 | 16 | 491* | 491* | no |
| Google Chrome (158.0.8127.108) | video (profile picker / initial launch) | 7 | 0 | 7 | 55 | 95 | 95 | no |
| Google Chrome (158.0.8127.108) | video (active tab) | 5 | 0 | 0 | 9 | 31 | 31 | no |

\* Cold-launch first reads immediately after spawning the browser (`834 ms` and `509 ms` on Safari; `491 ms` failed read on Dia). Steady-state reads once loaded were `21–47 ms` on Safari and `4–42 ms` on Dia, with zero wrong kinds.

Hung browser run: Safari (`kill -STOP` / `kill -CONT`), 5 reads, 0 successes, p50 `504 ms`, p95 `515 ms`, longest read `515 ms`, `two consecutive timeouts: yes` (well within `readDeadline + readTimeout` = `1.5 s`).
Background tab: Safari returned `documentation` with `video` open in a background tab (zero leakage, zero wrong kinds).
Google Chrome note: Under strict read-only Accessibility (Daybook never writes `AXEnhancedUserInterface` onto other apps), Chrome 158 returned `failed` on active web tabs (`0/5` successes, `9–31 ms`). Safe non-signal failure, never a wrong kind; excluded from macOS 27 verified browsers.

Result:
- macOS 27, Safari (`com.apple.Safari`): **pass**
- macOS 27, Dia (`company.thebrowser.dia`): **pass**
- macOS 27, Google Chrome (`com.google.Chrome`): **fail** (excluded by per-browser `SignalGate.verifiedSiteBrowsers[27]`)
