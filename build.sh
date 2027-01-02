#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "${PROJECT_DIR}"

APP_NAME="Daybook"
BUNDLE_ID="com.prabesh.daybook"
LOCAL_APP_DIR="${PROJECT_DIR}/${APP_NAME}.app"
PROMOTION_ROOT="${PROJECT_DIR}/.build"
PROMOTION_LOCK="${PROMOTION_ROOT}/promotion.lock"
CANDIDATE_APP_DIR="${PROMOTION_ROOT}/${APP_NAME}.app.candidate.$$"
BACKUP_APP_DIR="${PROMOTION_ROOT}/${APP_NAME}.app.backup.$$"
DEPLOYMENT_TARGET="14.0"
TARGET_TRIPLE="$(uname -m)-apple-macos${DEPLOYMENT_TARGET}"
# Raised by scripts/release.sh for each release. The build number must grow:
# it is what the updater compares.
APP_VERSION="1.21.0"
APP_BUILD="51"
# The updater checks this feed; the key verifies what it downloads. The
# matching private key lives in the Keychain (account Daybook).
UPDATE_FEED_URL="https://github.com/prabeshbhetwal/Daybook/releases/latest/download/appcast.xml"
UPDATE_PUBLIC_KEY="oVMwFmTRL3FCl/weIGgo7MQsJFRvSD7muBW936KkiQk="

RUN=0
TEST=0
CHECK=0
RELEASE=0
MAS=0
QUICK=0
for arg in "$@"; do
  case "$arg" in
    --run)     RUN=1 ;;
    --test)    TEST=1 ;;
    --check)   CHECK=1; TEST=1 ;;
    # The same checks from an unoptimised build, for a branch in progress:
    # minutes instead of half an hour. Never promoted, never released.
    --quick)   QUICK=1; CHECK=1; TEST=1 ;;
    # Shipping build: omits Sources/Verification, SelfTest, snapshots, gallery,
    # and fixture harnesses so the release binary contains only app code.
    --release) RELEASE=1 ;;
    # Mac App Store flavor: compiles with -DMAS_BUILD, enables App Sandbox
    # entitlements, omits Sparkle and out-of-container agent helpers.
    --mas)     MAS=1 ;;
    # The live app lives outside iCloud's Desktop and Documents, which
    # quarantine a bundle again after this script clears it
    # (docs/plans/2026-10-10-live-app-location.md), in the Applications
    # folder Finder shows.
    --install) TEST=1; LOCAL_APP_DIR="/Applications/${APP_NAME}.app" ;;
    *) echo "usage: $0 [--run] [--test] [--check] [--quick] [--release] [--mas] [--install]" >&2; exit 2 ;;
  esac
done
if [ "${QUICK}" -eq 1 ] && { [ "${RELEASE}" -eq 1 ] || [ "${RUN}" -eq 1 ]; }; then
  echo "error: --quick only checks; it cannot be combined with --release or --run" >&2
  exit 2
fi
if [ "${RELEASE}" -eq 1 ]; then
  TEST=0
fi
# A release bundle GitHub already compiled (scripts/release.sh --prebuilt):
# this run compiles nothing, and only signs, verifies and promotes it.
PREBUILT_APP="${DAYBOOK_PREBUILT_APP:-}"
if [ -n "${PREBUILT_APP}" ]; then
  if [ "${RELEASE}" -ne 1 ] || [ "${CHECK}" -eq 1 ] || [ "${MAS}" -eq 1 ] || [ "${RUN}" -eq 1 ]; then
    echo "error: DAYBOOK_PREBUILT_APP works only with --release on its own" >&2
    exit 2
  fi
  if [ ! -x "${PREBUILT_APP}/Contents/MacOS/${APP_NAME}" ]; then
    echo "error: no app at ${PREBUILT_APP}" >&2
    exit 1
  fi
fi
SPARKLE_DIR=""
if [ "${MAS}" -eq 0 ]; then
  # Fail before compilation if the direct-download bundle would be incomplete.
  ADAPTER_HELPERS=(scripts/daybook-agent-hook.py scripts/daybook-codex-bridge.py
                   adapters/opencode/package.json adapters/opencode/server.mjs)
  for helper in "${ADAPTER_HELPERS[@]}"; do
    if [ ! -f "${helper}" ] || [ ! -s "${helper}" ] || [ -L "${helper}" ]; then
      echo "error: missing or unsafe required AgentAdapters helper: ${helper}" >&2
      exit 1
    fi
  done
  SPARKLE_DIR="$("${PROJECT_DIR}/scripts/fetch-sparkle.sh")"
fi

# Build only in an isolated directory. The local bundle remains untouched until
# compilation, signing, strict verification, and any requested self-test pass.
STAGE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/${APP_NAME}.XXXXXX")"
APP_DIR="${STAGE_ROOT}/${APP_NAME}.app"
LOCK_HELD=0
SIGN_KEYCHAIN_UNLOCKED=0
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

# Whatever stops the build, the previous local app is back in place and this
# run's leftovers are gone.
cleanup() {
  status=$?
  if [ "${SIGN_KEYCHAIN_UNLOCKED}" -eq 1 ]; then
    if ! /usr/bin/security lock-keychain "${DAYBOOK_SIGN_KEYCHAIN}"; then
      echo "error: could not re-lock the Daybook signing keychain. Lock it in Keychain Access." >&2
      if [ "${status}" -eq 0 ]; then status=1; fi
    fi
  fi
  if [ -n "${CORE_CHECK:-}" ]; then
    kill "${CORE_CHECK}" 2>/dev/null || true
    wait "${CORE_CHECK}" 2>/dev/null || true
  fi
  if [ -e "${BACKUP_APP_DIR}" ] && [ ! -e "${LOCAL_APP_DIR}" ]; then
    mv "${BACKUP_APP_DIR}" "${LOCAL_APP_DIR}" && echo "Restored the previous local app." >&2
  fi
  # The self-test registers the staged app with Launch Services, and the
  # record stays at this path after the folder goes, even when the app was
  # moved out to be promoted. 206 had built up by 10 October 2026, when
  # System Settings reopened Daybook by bundle identifier and Launch
  # Services picked an old worktree's copy.
  "${LSREGISTER}" -u "${APP_DIR}" >/dev/null 2>&1 || true
  if [ -n "${SELFTEST_APP_DIR:-}" ]; then
    "${LSREGISTER}" -u "${SELFTEST_APP_DIR}" >/dev/null 2>&1 || true
  fi
  rm -rf "${STAGE_ROOT}" "${CANDIDATE_APP_DIR}"
  if [ -e "${LOCAL_APP_DIR}" ]; then rm -rf "${BACKUP_APP_DIR}"; fi
  if [ "${LOCK_HELD}" -eq 1 ]; then rmdir "${PROMOTION_LOCK}" || true; fi
  exit "${status}"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

MACOS_DIR="${APP_DIR}/Contents/MacOS"
RESOURCES_DIR="${APP_DIR}/Contents/Resources"
BINARY="${MACOS_DIR}/${APP_NAME}"

mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}" "${RESOURCES_DIR}/en.lproj"

# What a guard's grep pipeline found: true when its last stage printed a line.
# grep exits 1 when it finds nothing and 2 when it could not search at all (a
# broken pattern, a missing folder); read as "nothing found", that second case
# would pass every build in silence. So any stage above 1 stops the build.
# Call it straight after the pipeline: `guard_found "${PIPESTATUS[@]}"`.
guard_found() {
  local status
  for status in "$@"; do
    if [ "${status}" -gt 1 ]; then
      echo "error: a build guard could not search (grep exited ${status}), so it checked nothing; fix its pattern" >&2
      exit 1
    fi
  done
  [ "${!#}" -eq 0 ]
}

# SessionEngine and SessionStore each span several files, so Swift's `private`
# can no longer keep their internals in. This does: no other file may call
# their helpers, read their bookkeeping, or set the state they publish.
# Arguments: the name callers use, the owning files' path prefix, the internal
# members, and the members only the owner may set.
keep_internals() {
  grep -rnE "${1}\.(${3})([^A-Za-z0-9_]|$)|${1}\.(${4})[[:space:]]*[-+*/]?=[^=]" \
       Sources --include='*.swift' | grep -v "^${2}"
  guard_found "${PIPESTATUS[@]}"
}
if keep_internals engine Sources/Core/SessionEngine \
  'absenceOutgrewCap|addPausedSpan|agentSpans|apply|applyExactCorrectionState|archiveCandidate|archiveCurrentSession|automaticPauseDeadline|awayInterval|awayReturnedAt|beginFreshSession|cancelDwell|closeBreak|closeSecondAbsence|closedAbsence|refusedAbsence|noteReturnToRefusedEnd|askAboutClosedAbsence|noteClosedAbsence|completeLongAway|continuedThread|correctionGeneration|decisionStartDate|departureApp|elapsed\(endingAt|endAbsentSession|endAtSecondAbsence|endBreakAppPauseWhileAwaiting|endDeclaredAway|endHandOff|endIdlePause|endStretch|endWatchingPause|enterPause|handOffSince|interval|isAwaitingCorrection|isSelf|lastEraseFailure|leavePause|legacyActiveRecordID|linkCreditRecords|liveCorrectionGeneration|liveGeneration|noteQuietWhileAwaiting|now|ownBundleID|pauseMeansNobodyHere|pauseStartDate|pausedSpans|pendingDwell|pendingRests|reconcileAwayReceipt|recordApp|recordAway|recordStartedBreak|resolve|resolveAway|restorableBreak|saveRests|scheduleBreakDwellIfNeeded|scheduleDwell|schedulesDwell|secondAbsenceOutgrewCap|shadowAway|startBreakAppPauseWhileAwaiting|startedBreakRecord|synchroniseCommittedCorrectionMetadata|transitionFrom[A-Za-z]*|transitionRevision|tripUnderWaySpan|trustedPausedSpans|validateDecisionEffects|workBeforePendingAway' \
  'activeAutomaticAction|activeBreak|activeDetectedApp|activeIsAuto|activeProvenance|activeRecordID|activeThreadID|activeThreadWasContinued|activeWorkType|awayDecisionError|awayDecisions|currentAppBundleID|currentAppName|lastAwayDecision|lastEndedBreak|lastLongAwayTransition|pendingDecisionID|sessionStartDate|state|totalPausedDuration'; then
  echo "error: the lines above reach into the internals of Sources/Core/SessionEngine*.swift; add a method there instead" >&2
  exit 1
fi
# PersistenceStore, also often called `store`, has its own automaticActivityRecord,
# savedActivities and state, so those three setters cannot be told apart here.
if keep_internals store Sources/App/SessionStore \
  'LiveFrame|activityEvidence|afterBreakEnded|agentTimelineArchiveRevision|agentTimelineCache|appliedDefaultWorkType|apply|applyPomodoroPreferences|awardClosingGoalDay|awardObservation|awardPastCache|breakEndRetryAfter|cachedTypical|cachedTypicalMinute|calendarExclusionMemory|callCache|categoryCorrections|clockWatch|closeEmptyParkFieldIfSessionStarted|completePomodoroWorkReachedZeroIfNeeded|currentBreakPlan|deferredAutomationPending|earliestDayCache|earnedAwardArchive|effectiveBreakPlanForPomodoro|frontmostApplication|fullInsightsVisible|handlePomodoroBreakEnded|historyAppLensCache|historyMonthInsightClaims|historySearchAppsCache|historySearchIndex|historySearchMatchesCache|historySearchNames|historySearchWarmPass|historySortedUsageCache|idle|insightMonthStamp|insightWeekStamp|isReplacingSessionForPomodoro|lastLiveFrame|lastSettledBreak|lastTrafficRead|linkStartedBreakToPomodoroIfActive|mergePair|noteBeatReading|notePomodoroAwayDecision|notePomodoroSystemAwayBegan|notePomodoroSystemPresenceConfirmed|observeStandalonePomodoroIdle|parkedWorkCache|pendingWakeActivation|pomodoroAutoBreakHeld|presenceGate|previousHandedOffForPomodoro|previousSessionStateForPomodoro|previousSessionThreadForPomodoro|quietSampler|readDisplayAwake|rebindPomodoroToActiveSession|recordableBreakLength|refreshBreak|refreshVisibleInsights|rejudgingClosedGoals|restorePomodoroOnInit|schedulesTicker|settleEndedBreak|sharingMemory|sharingRemovals|skipAdvancingBreakToNextRound|startTicker|stopTicker|storyHoles|sustained|syncBreakRemaining|syncPomodoroClock|syncPomodoroWithSessionState|tick|tickBreak|tickPomodoro|ticker|trafficReadPending|undoRestoringRecords|updateTicker|watchingCache|workLoad|workTraffic' \
  'activityAutomationError|breakCountdown|breakRemaining|canUndoCorrection|correctionError|dashboardArchiveReadModelGeneration|dashboardReadModelGeneration|elapsed|goal|historyIndexGeneration|historyMenuApp|historyMenuWorkType|historyParsedSearch|historySearchText|isBreakDue|isOutsideWorkingHours|longestToday|nextBreakTier|pendingBreakPrompt|pendingActivityChoice|pendingAway|pendingAwayRange|pomodoroOvertime|pomodoroProgress|pomodoroRemaining|pomodoroRemainingShare|previousSession|quickStarts|reviewReadModelGeneration|sessionsToday|streak|streakBest|suggestedBreakLength|threadElapsed|todayTotal|trackedToday|weekBars'; then
  echo "error: the lines above reach into the internals of Sources/App/SessionStore*.swift; add a method there instead" >&2
  exit 1
fi

# Type comes from roles. A view names what its text is and
# Tokens.Typography fixes the size, weight and face; a raw size, a system text
# style or a reweighted role is how one role came to be drawn five ways. A
# weight may still change with state (`.weight(selected ? … : …)`).
type_outside_roles() {
  local found=1
  grep -rnE '\.system\(size:|Font\.system\(|Typography\.Size\.|\.fontWeight\(|\.bold\(\)|Typography\.[A-Za-z]+[[:space:]]*\.weight\(\.' \
      Sources/App Sources/Design Sources/Surfaces --include='*.swift' \
    | grep -v '^Sources/Design/Typography.swift:' \
    | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//'
  if guard_found "${PIPESTATUS[@]}"; then found=0; fi
  grep -rnE 'font\(|Font' Sources/App Sources/Design Sources/Surfaces --include='*.swift' \
    | grep -E '[(?:][[:space:]]*\.(largeTitle|title|title2|title3|headline|subheadline|body|callout|footnote|caption|caption2)([^A-Za-z0-9_(]|$)' \
    | grep -v '^Sources/Design/Typography.swift:' \
    | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//'
  if guard_found "${PIPESTATUS[@]}"; then found=0; fi
  return "${found}"
}
if type_outside_roles; then
  echo "error: the lines above set type outside Tokens.Typography; use a role from Sources/Design/Typography.swift" >&2
  exit 1
fi

# Lengths come from the zoom. A view takes a token or `N.zoomed` where a number
# becomes a length; a bare number there is how one surface came to ignore the
# setting. NUM is any number but 0 and 1 (hairlines are fixed by design), with
# `_` digit separators allowed. A line that is meant to stay fixed says
# `// zoom: fixed`.
lengths_outside_zoom() {
  local num='-?([2-9]|[1-9][0-9_]*[0-9]|1\.[0-9]*[1-9][0-9]*)(\.[0-9]+)?([^0-9._]|$)'
  local patterns=(
    "\.padding\(([^()]*, *)?${num}"
    "spacing: *${num}"
    "(^|[^A-Za-z])(width|height|minWidth|maxWidth|idealWidth|minHeight|maxHeight|idealHeight): *${num}"
    "cornerRadius: *${num}"
    "lineWidth: *${num}"
    "\.offset\(.*(x|y): *${num}"
    "(^|[^A-Za-z.])(size|diameter): *${num}"
    "(top|leading|bottom|trailing): *${num}"
  )
  local args=() pattern
  for pattern in "${patterns[@]}"; do args+=(-e "${pattern}"); done
  grep -rnE "${args[@]}" Sources/App Sources/Design Sources/Surfaces --include='*.swift' \
    | grep -v 'zoom: fixed' \
    | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//'
  guard_found "${PIPESTATUS[@]}"
}
if lengths_outside_zoom; then
  echo "error: the lines above set a length outside the zoom; use a token or N.zoomed (Sources/Design/Zoomed.swift)" >&2
  exit 1
fi

# Supporting text takes StoryStyle.supportingInk. The system's secondary ink is
# 3.8:1 on the light surfaces, under the 4.5:1 text needs, and tertiary and
# quaternary are paler still; supporting text kept coming back in them. A line
# that keeps one on purpose (a drawn mark, a disabled control, display-size
# type, the menu bar item) says `// ink: quiet, <why>`. Comment lines are
# skipped.
faint_ink_outside_quiet() {
  grep -rnE '(^|[^A-Za-z0-9_])\.(secondary|tertiary|quaternary|quinary)([^A-Za-z0-9_]|$)|Color\.(secondary|tertiary|quaternary|quinary)' \
      Sources/App Sources/Design Sources/Surfaces --include='*.swift' \
    | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' \
    | grep -v 'ink: quiet'
  guard_found "${PIPESTATUS[@]}"
}
if faint_ink_outside_quiet; then
  echo "error: the lines above use a faint system ink; supporting text takes StoryStyle.supportingInk, or the line says // ink: quiet, <why>" >&2
  exit 1
fi

# The app's copy says "on-device AI". "Apple Intelligence" is Apple's name for
# its own feature: a string keeps it only where it sends the person to that
# switch in System Settings, or as a search word, and says `// name: Apple's`.
# Apple reserves its apple.intelligence symbol for beside that name, so the app
# draws sparkles and the symbol appears nowhere in Sources. Comment lines are
# skipped.
apple_names_in_copy() {
  local found=1
  grep -rnE '"[^"]*Apple Intelligence[^"]*"' Sources/App Sources/Design Sources/Surfaces --include='*.swift' \
    | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' \
    | grep -v "name: Apple's"
  if guard_found "${PIPESTATUS[@]}"; then found=0; fi
  grep -rn 'apple\.intelligence' Sources --include='*.swift'
  if guard_found "${PIPESTATUS[@]}"; then found=0; fi
  return "${found}"
}
if apple_names_in_copy; then
  echo "error: the lines above name Apple Intelligence in the app's copy or draw its symbol; say \"on-device AI\" and use sparkles, or mark a System Settings pointer // name: Apple's" >&2
  exit 1
fi

# Checks and review modes keep preferences in memory. A real suite is a
# domain cfprefsd tracks and writes a plist for; hundreds a run exhausted its
# file descriptors on 9 October 2026, after which no app on the Mac could
# save its settings. The app itself uses the standard domain. A line that
# must open a real suite says `// prefs: real`.
real_preference_suites() {
  grep -rnE 'UserDefaults\(suiteName:|\.standard\.removePersistentDomain' Sources --include='*.swift' \
    | grep -v '^Sources/Core/MemoryDefaults.swift:' \
    | grep -v 'prefs: real'
  guard_found "${PIPESTATUS[@]}"
}
if real_preference_suites; then
  echo "error: the lines above open a real preferences suite; use MemoryDefaults.suite(named:) (Sources/Core/MemoryDefaults.swift)" >&2
  exit 1
fi

if [ -n "${PREBUILT_APP}" ]; then
  echo "Using the app already built at ${PREBUILT_APP}…"
  rm -rf "${APP_DIR}"
  ditto --noextattr --noqtn "${PREBUILT_APP}" "${APP_DIR}"
else # Compile and assemble the bundle; closed just before signing.
echo "Compiling for ${TARGET_TRIPLE}$([ "${MAS}" -eq 1 ] && echo ' (Mac App Store)' || true)…"
SOURCE_FILES=()
SWIFTC_DEFINE_FLAGS=()
CORE_DEFINE_FLAGS=()
if [ "${MAS}" -eq 1 ]; then
  SWIFTC_DEFINE_FLAGS+=(-DMAS_BUILD)
  CORE_DEFINE_FLAGS+=(-DMAS_BUILD)
fi
if [ "${RELEASE}" -eq 1 ]; then
  while IFS= read -r source_file; do
    case "${source_file}" in
      Sources/Verification/*|Sources/SelfTest.swift|Sources/Surfaces/Snapshot*.swift|Sources/Surfaces/GalleryView.swift|Sources/Surfaces/FixtureFactory+HistoryFront.swift)
        continue ;;
    esac
    SOURCE_FILES+=("${source_file}")
  done < <(find Sources -name '*.swift' -print | LC_ALL=C sort)
else
  SWIFTC_DEFINE_FLAGS+=(-DDAYBOOK_VERIFICATION)
  while IFS= read -r source_file; do
    SOURCE_FILES+=("${source_file}")
  done < <(find Sources -name '*.swift' -print | LC_ALL=C sort)
fi

if [ "${#SOURCE_FILES[@]}" -eq 0 ]; then
  echo "error: no Swift source files found under Sources" >&2
  exit 1
fi

# The layers point one way, Core → App → Design/Surfaces, so Core must compile
# with nothing above it. Typecheck it alone beside the real build: it takes
# no extra wall time, and the full build alone cannot see a Core file using an
# App type.
find Sources/Core -name '*.swift' -exec swiftc -typecheck -parse-as-library \
  -swift-version 5 -warnings-as-errors -target "${TARGET_TRIPLE}" \
  ${CORE_DEFINE_FLAGS[@]+"${CORE_DEFINE_FLAGS[@]}"} {} + &
CORE_CHECK=$!

LINK_FLAGS=(-framework Cocoa)
if [ "${MAS}" -eq 0 ]; then
  LINK_FLAGS+=(-F "${SPARKLE_DIR}" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
fi

# -Osize over -O: the code section is 41% smaller and the self-tests run no
# slower (measured 2026-09-30: 17.0s against 19.4s), so there is nothing to
# trade. The app is idle-bound; its speed is in what it does not do per tick.
if [ "${QUICK}" -eq 1 ]; then
  # One object per file in a folder of its own, then a separate link: the
  # driver's temporary objects are gone by the time a combined run links.
  OBJECTS_DIR="${STAGE_ROOT}/objects"
  mkdir -p "${OBJECTS_DIR}"
  ABSOLUTE_SOURCES=()
  for source_file in "${SOURCE_FILES[@]}"; do
    ABSOLUTE_SOURCES+=("${PROJECT_DIR}/${source_file}")
  done
  FRAMEWORK_FLAGS=()
  [ -z "${SPARKLE_DIR}" ] || FRAMEWORK_FLAGS=(-F "${SPARKLE_DIR}")
  (cd "${OBJECTS_DIR}" && swiftc -c -Onone -enable-batch-mode -j "$(sysctl -n hw.ncpu)" \
    -module-name "${APP_NAME}" -swift-version 5 -warnings-as-errors -parse-as-library \
    -target "${TARGET_TRIPLE}" \
    ${SWIFTC_DEFINE_FLAGS[@]+"${SWIFTC_DEFINE_FLAGS[@]}"} \
    ${FRAMEWORK_FLAGS[@]+"${FRAMEWORK_FLAGS[@]}"} \
    "${ABSOLUTE_SOURCES[@]}")
  swiftc -target "${TARGET_TRIPLE}" "${LINK_FLAGS[@]}" \
    -o "${BINARY}" "${OBJECTS_DIR}"/*.o
else
swiftc \
  -Osize \
  -whole-module-optimization \
  -swift-version 5 \
  -warnings-as-errors \
  -parse-as-library \
  -target "${TARGET_TRIPLE}" \
  ${SWIFTC_DEFINE_FLAGS[@]+"${SWIFTC_DEFINE_FLAGS[@]}"} \
  "${LINK_FLAGS[@]}" \
  -o "${BINARY}" \
  "${SOURCE_FILES[@]}"
fi

if ! wait "${CORE_CHECK}"; then
  echo "error: Sources/Core does not compile on its own; move what it needs into Core" >&2
  exit 1
fi

# Local symbols are half the binary and serve only `sample` and crash reports.
# Strip them unless a profiling run asks to keep them: FC_KEEP_SYMBOLS=1.
if [ -z "${FC_KEEP_SYMBOLS:-}" ]; then
  strip -x "${BINARY}"
fi

# The updater ships inside the Direct Download app only. Copied without
# extended attributes or quarantine: the framework's symlinks carry
# com.apple.provenance, which codesign rejects as "detritus".
if [ "${MAS}" -eq 0 ]; then
  FRAMEWORKS_DIR="${APP_DIR}/Contents/Frameworks"
  mkdir -p "${FRAMEWORKS_DIR}"
  ditto --noextattr --noqtn "${SPARKLE_DIR}/Sparkle.framework" "${FRAMEWORKS_DIR}/Sparkle.framework"
fi

# Optional app icon. Compile the appearance-aware `.icon` bundle with `actool`
# so macOS switches Finder/Dock/Spotlight between Light and Dark automatically,
# while also bundling `AppIcon.icns` (macOS 14/15 fallback) and Light/Dark PNG
# variants for runtime OS-appearance syncing and in-app Settings previews.
ICON_BUNDLE="Assets/AppIcon.icon"
ICON_SOURCE="Assets/AppIcon.png"
ICON_DARK_SOURCE="Assets/AppIcon-Dark.png"
ICON_TILE_LIGHT_SOURCE="${ICON_BUNDLE}/Assets/Daybook-Light.png"
ICON_TILE_DARK_SOURCE="${ICON_BUNDLE}/Assets/Daybook-Dark.png"
ICON_KEYS=""
if [ -d "${ICON_BUNDLE}" ] || [ -f "${ICON_SOURCE}" ]; then
  ICON_CACHE_DIR=".build/icon-cache"
  ICON_INPUTS=()
  for candidate in \
    "${ICON_BUNDLE}/icon.json" \
    "${ICON_TILE_LIGHT_SOURCE}" \
    "${ICON_TILE_DARK_SOURCE}" \
    "${ICON_SOURCE}" \
    "${ICON_DARK_SOURCE}"; do
    if [ -f "${candidate}" ]; then
      ICON_INPUTS+=("${candidate}")
    fi
  done
  ICON_HASH="$({ printf 'deploy=%s\n' "${DEPLOYMENT_TARGET}"; shasum -a 256 "${ICON_INPUTS[@]}"; } | shasum -a 256 | awk '{print $1}')"
  ICON_CACHE_ENTRY="${ICON_CACHE_DIR}/${ICON_HASH}"
  if [ ! -f "${ICON_CACHE_ENTRY}/AppIcon.icns" ]; then
    ICON_BUILD="${STAGE_ROOT}/icon-build"
    mkdir -p "${ICON_BUILD}/out" "${ICON_CACHE_DIR}"

    if [ -d "${ICON_BUNDLE}" ] && xcrun --find actool >/dev/null 2>&1; then
      xcrun actool "${ICON_BUNDLE}" \
        --compile "${ICON_BUILD}/out" \
        --platform macosx \
        --minimum-deployment-target "${DEPLOYMENT_TARGET}" \
        --app-icon AppIcon \
        --output-partial-info-plist "${ICON_BUILD}/partial.plist" \
        --output-format human-readable-text >/dev/null
    elif [ -f "${ICON_SOURCE}" ]; then
      ICONSET="${ICON_BUILD}/AppIcon.iconset"
      mkdir -p "${ICONSET}"
      WIDTH="$(sips -g pixelWidth "${ICON_SOURCE}" | awk '/pixelWidth/{print $2}')"
      HEIGHT="$(sips -g pixelHeight "${ICON_SOURCE}" | awk '/pixelHeight/{print $2}')"
      SQUARE="${ICON_SOURCE}"
      if [ "${WIDTH}" != "${HEIGHT}" ]; then
        SIDE="${WIDTH}"; [ "${HEIGHT}" -lt "${WIDTH}" ] && SIDE="${HEIGHT}"
        SQUARE="${ICON_BUILD}/square.png"
        echo "Icon source is ${WIDTH}x${HEIGHT}; centre-cropping to ${SIDE}x${SIDE}." >&2
        sips -c "${SIDE}" "${SIDE}" "${ICON_SOURCE}" --out "${SQUARE}" >/dev/null
      fi
      for spec in "16 icon_16x16" "32 icon_16x16@2x" "32 icon_32x32" "64 icon_32x32@2x" \
                  "128 icon_128x128" "256 icon_128x128@2x" "256 icon_256x256" \
                  "512 icon_256x256@2x" "512 icon_512x512" "1024 icon_512x512@2x"; do
        size="${spec%% *}"
        name="${spec##* }"
        sips -s format png -z "${size}" "${size}" "${SQUARE}" \
          --out "${ICONSET}/${name}.png" >/dev/null
      done
      iconutil -c icns "${ICONSET}" -o "${ICON_BUILD}/out/AppIcon.icns"
    fi

    if [ -f "${ICON_SOURCE}" ]; then
      sips -s format png -z 512 512 "${ICON_SOURCE}" --out "${ICON_BUILD}/out/AppIconLight.png" >/dev/null
    fi
    if [ -f "${ICON_DARK_SOURCE}" ]; then
      sips -s format png -z 512 512 "${ICON_DARK_SOURCE}" --out "${ICON_BUILD}/out/AppIconDark.png" >/dev/null
    fi
    if [ -f "${ICON_TILE_LIGHT_SOURCE}" ]; then
      sips -s format png -z 256 256 "${ICON_TILE_LIGHT_SOURCE}" --out "${ICON_BUILD}/out/AppIconTileLight.png" >/dev/null
    fi
    if [ -f "${ICON_TILE_DARK_SOURCE}" ]; then
      sips -s format png -z 256 256 "${ICON_TILE_DARK_SOURCE}" --out "${ICON_BUILD}/out/AppIconTileDark.png" >/dev/null
    fi

    rm -rf "${ICON_CACHE_DIR}"/*
    mkdir -p "${ICON_CACHE_ENTRY}"
    cp -R "${ICON_BUILD}/out/." "${ICON_CACHE_ENTRY}/"
    rm -rf "${ICON_BUILD}"
  fi

  for icon_asset in AppIcon.icns Assets.car AppIconLight.png AppIconDark.png AppIconTileLight.png AppIconTileDark.png; do
    if [ -f "${ICON_CACHE_ENTRY}/${icon_asset}" ]; then
      cp "${ICON_CACHE_ENTRY}/${icon_asset}" "${RESOURCES_DIR}/${icon_asset}"
    fi
  done
  ICON_KEYS=$'\t<key>CFBundleIconFile</key>\n\t<string>AppIcon</string>\n\t<key>CFBundleIconName</key>\n\t<string>AppIcon</string>'
  if [ -f "${RESOURCES_DIR}/Assets.car" ]; then
    echo "Icon: ${RESOURCES_DIR}/Assets.car + ${RESOURCES_DIR}/AppIcon.icns"
  else
    echo "Icon: ${RESOURCES_DIR}/AppIcon.icns"
  fi
else
  echo "No ${ICON_BUNDLE} or ${ICON_SOURCE} found — building without an app icon." >&2
fi

FLAVOR_PLIST_KEYS=""
if [ "${MAS}" -eq 0 ]; then
  FLAVOR_PLIST_KEYS=$'\t<key>SUFeedURL</key>\n\t<string>'"${UPDATE_FEED_URL}"$'</string>\n\t<key>SUPublicEDKey</key>\n\t<string>'"${UPDATE_PUBLIC_KEY}"$'</string>\n\t<key>SUEnableAutomaticChecks</key>\n\t<true/>\n\t<key>SUScheduledCheckInterval</key>\n\t<integer>604800</integer>\n\t<key>SUAllowsAutomaticUpdates</key>\n\t<true/>'
else
  FLAVOR_PLIST_KEYS=$'\t<key>NSUbiquitousContainers</key>\n\t<dict>\n\t\t<key>iCloud.com.prabesh.daybook</key>\n\t\t<dict>\n\t\t\t<key>NSUbiquitousContainerIsDocumentScopePublic</key>\n\t\t\t<true/>\n\t\t\t<key>NSUbiquitousContainerName</key>\n\t\t\t<string>Daybook</string>\n\t\t\t<key>NSUbiquitousContainerSupportedFolderLevels</key>\n\t\t\t<string>Any</string>\n\t\t</dict>\n\t</dict>'
fi

cat > "${APP_DIR}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleExecutable</key>
	<string>${APP_NAME}</string>
	<key>CFBundleIdentifier</key>
	<string>${BUNDLE_ID}</string>
	<key>CFBundleName</key>
	<string>${APP_NAME}</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>${APP_VERSION}</string>
	<key>CFBundleVersion</key>
	<string>${APP_BUILD}</string>
	<key>LSApplicationCategoryType</key>
	<string>public.app-category.productivity</string>
	<key>ITSAppUsesNonExemptEncryption</key>
	<false/>
	<key>NSHumanReadableCopyright</key>
	<string>Copyright © 2026 Prabesh Bhetwal. All rights reserved.</string>
${FLAVOR_PLIST_KEYS}
	<key>LSMinimumSystemVersion</key>
	<string>${DEPLOYMENT_TARGET}</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSPrincipalClass</key>
	<string>NSApplication</string>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSMicrophoneUsageDescription</key>
	<string>Daybook uses the microphone only while you click the dictate button to record spoken session notes.</string>
	<key>NSSpeechRecognitionUsageDescription</key>
	<string>Spoken session notes are turned into text, on this Mac where your language allows it.</string>
	<key>NSCalendarsFullAccessUsageDescription</key>
	<string>Daybook reads calendar and account names and upcoming event titles, times, status and availability in memory, to show the time your meetings leave. Daybook saves locally only which calendars you turned off, by identifier, and the name and time of a meeting you choose for a session, never anything else.</string>
${ICON_KEYS}
</dict>
</plist>
PLIST

printf 'APPL????' > "${APP_DIR}/Contents/PkgInfo"

if [ -f "${PROJECT_DIR}/PrivacyInfo.xcprivacy" ]; then
  install -m 0644 "${PROJECT_DIR}/PrivacyInfo.xcprivacy" "${RESOURCES_DIR}/PrivacyInfo.xcprivacy"
elif [ "${MAS}" -eq 1 ]; then
  echo "error: PrivacyInfo.xcprivacy is required for --mas builds" >&2
  exit 1
fi

# Bundle the read-only AI agent adapter helpers as plain resource files in
# Direct Download builds only; App Store builds omit external-config scripts.
if [ "${MAS}" -eq 0 ]; then
  ADAPTER_RES_DIR="${RESOURCES_DIR}/AgentAdapters"
  mkdir -p "${ADAPTER_RES_DIR}/opencode"
  for helper in "${ADAPTER_HELPERS[@]}"; do
    install -m 0644 "${helper}" "${ADAPTER_RES_DIR}/${helper#*/}"
  done
  # What's New and its version history are read from the release notes.
  install -m 0644 "${PROJECT_DIR}/CHANGELOG.md" "${RESOURCES_DIR}/CHANGELOG.md"
fi
fi # PREBUILT_APP

# Filesystem metadata can be re-applied by a file provider. Clear it both
# immediately before signing and immediately before strict verification.
# Signing identity priority:
#   1. Explicit DAYBOOK_SIGN_IDENTITY environment variable
#   2. Valid Apple "Developer ID Application" certificate in Keychain
#   3. Persistent local "Daybook Local Signing" certificate in Keychain
#      (keeps the designated requirement pinned to the same certificate leaf
#      across updates so macOS TCC preserves Input Monitoring & Accessibility)
#   4. Ad-hoc (`-`) fallback for GitHub CI runners and fresh contributor machines.
SIGN_IDENTITY=""
SIGN_LABEL=""
SIGN_KEYCHAIN=""
SIGN_IS_DEVELOPER_ID=0
DAYBOOK_SIGN_KEYCHAIN="${HOME}/Library/Keychains/daybook-signing.keychain-db"
# Verification bundles are never promoted. Keep checks out of user keychains.
if [ "${CHECK}" -eq 1 ]; then
  SIGN_IDENTITY="-"
  SIGN_LABEL="ad-hoc (-)"
elif [ -n "${DAYBOOK_SIGN_IDENTITY:-}" ]; then
  SIGN_IDENTITY="${DAYBOOK_SIGN_IDENTITY}"
  SIGN_LABEL="${DAYBOOK_SIGN_IDENTITY}"
  case "${DAYBOOK_SIGN_IDENTITY}" in
    "Developer ID Application:"*) SIGN_IS_DEVELOPER_ID=1 ;;
  esac
else
  DEV_ID_LINE="$(security find-identity -v -p codesigning 2>/dev/null \
    | grep '"Developer ID Application:' | head -1 || true)"
  if [ -n "${DEV_ID_LINE}" ]; then
    SIGN_IDENTITY="$(echo "${DEV_ID_LINE}" | sed -n 's/^[[:space:]]*[0-9][0-9]*)[[:space:]]*\([0-9A-Fa-f]\{40\}\)[[:space:]]*".*/\1/p')"
    SIGN_LABEL="$(echo "${DEV_ID_LINE}" | sed -n 's/.*"\([^"]*\)".*/\1/p')"
    SIGN_IS_DEVELOPER_ID=1
  else
    LOCAL_CERT_NAME="${DAYBOOK_LOCAL_CERT_NAME:-Daybook Local Signing}"
    LOCAL_ID_LINE=""
    if [ -L "${DAYBOOK_SIGN_KEYCHAIN}" ]; then
      echo "error: refusing to unlock a symlinked signing keychain." >&2
      exit 1
    elif [ -f "${DAYBOOK_SIGN_KEYCHAIN}" ]; then
      # The login item can require approval. Headless builders can instead
      # supply the same hex secret on a dedicated descriptor (see setup).
      set +x
      unset kc_pass
      if [ -n "${DAYBOOK_SIGN_PASSWORD_FD:-}" ]; then
        [[ "${DAYBOOK_SIGN_PASSWORD_FD}" =~ ^[0-9]+$ ]] &&
          IFS= read -r kc_pass <&"${DAYBOOK_SIGN_PASSWORD_FD}" || {
            echo "error: could not read the signing password descriptor." >&2
            exit 1
          }
      elif ! kc_pass="$(/usr/bin/security find-generic-password -a Daybook -s daybook-signing-keychain -w "${HOME}/Library/Keychains/login.keychain-db")"; then
        echo "error: approve access to the Daybook signing password or supply DAYBOOK_SIGN_PASSWORD_FD." >&2
        exit 1
      fi
      # One command on stdin keeps the secret out of process arguments.
      # Refuse syntax that could inject another security command.
      if ! [[ "${kc_pass}" =~ ^[0-9a-fA-F]{48}$ ]] ||
         [[ "${DAYBOOK_SIGN_KEYCHAIN}" == *[\"\\$'\n'$'\r']* ]] ||
         ! printf 'unlock-keychain -p %s "%s"\n' "${kc_pass}" "${DAYBOOK_SIGN_KEYCHAIN}" | /usr/bin/security -i; then
        echo "error: failed to unlock the Daybook signing keychain. Check its password in Keychain Access." >&2
        exit 1
      fi
      SIGN_KEYCHAIN_UNLOCKED=1
      unset kc_pass
      SIGN_KEYCHAIN="${DAYBOOK_SIGN_KEYCHAIN}"
      identities="$(/usr/bin/security find-identity -p codesigning "${SIGN_KEYCHAIN}")"
      LOCAL_ID_LINE="$(printf '%s\n' "${identities}" | grep -F "\"${LOCAL_CERT_NAME}\"" | head -1)" || {
        echo "error: expected local signing identity missing. Inspect the signing keychain in Keychain Access." >&2
        exit 1
      }
    else
      LOCAL_ID_LINE="$(security find-identity -p codesigning 2>/dev/null \
        | grep -F "\"${LOCAL_CERT_NAME}\"" | head -1 || true)"
    fi
    if [ -n "${LOCAL_ID_LINE}" ]; then
      SIGN_IDENTITY="$(echo "${LOCAL_ID_LINE}" | sed -n 's/^[[:space:]]*[0-9][0-9]*)[[:space:]]*\([0-9A-Fa-f]\{40\}\)[[:space:]]*".*/\1/p')"
      SIGN_LABEL="${LOCAL_CERT_NAME}"
    else
      SIGN_IDENTITY="-"
      SIGN_LABEL="ad-hoc (-)"
    fi
  fi
fi

# Sign nested Sparkle components inside-out before signing the outer bundle so
# nested code checks (`codesign --verify --deep --strict` and Sparkle's
# `kSecCSCheckNestedCode`) stay clean with both local and Developer ID certs.
sign_app_bundle() {
  local target="$1"
  local log="$2"
  local extra_flags=()
  if [ -n "${SIGN_KEYCHAIN}" ]; then
    extra_flags+=(--keychain "${SIGN_KEYCHAIN}")
  fi
  if [ "${SIGN_IS_DEVELOPER_ID}" -eq 1 ]; then
    extra_flags+=(--options runtime --timestamp)
  fi
  local sparkle_ver="${target}/Contents/Frameworks/Sparkle.framework/Versions/B"
  if [ -d "${sparkle_ver}" ]; then
    for nested in \
      "${sparkle_ver}/XPCServices/Installer.xpc" \
      "${sparkle_ver}/XPCServices/Downloader.xpc" \
      "${sparkle_ver}/Autoupdate" \
      "${sparkle_ver}/Updater.app"; do
      if [ -e "${nested}" ]; then
        codesign --force "${extra_flags[@]+"${extra_flags[@]}"}" --sign "${SIGN_IDENTITY}" "${nested}" 2>>"${log}" || return 1
      fi
    done
    codesign --force "${extra_flags[@]+"${extra_flags[@]}"}" --sign "${SIGN_IDENTITY}" "${target}/Contents/Frameworks/Sparkle.framework" 2>>"${log}" || return 1
  fi
  local app_extra_flags=("${extra_flags[@]+"${extra_flags[@]}"}")
  if [ "${MAS}" -eq 1 ]; then
    if [ ! -f "${PROJECT_DIR}/Daybook-MAS.entitlements" ]; then
      echo "error: Daybook-MAS.entitlements is missing" >>"${log}"
      return 1
    fi
    app_extra_flags+=(--entitlements "${PROJECT_DIR}/Daybook-MAS.entitlements")
  else
    if [ ! -f "${PROJECT_DIR}/Daybook-Direct.entitlements" ]; then
      echo "error: Daybook-Direct.entitlements is missing" >>"${log}"
      return 1
    fi
    app_extra_flags+=(--entitlements "${PROJECT_DIR}/Daybook-Direct.entitlements")
  fi
  codesign --force "${app_extra_flags[@]+"${app_extra_flags[@]}"}" --sign "${SIGN_IDENTITY}" "${target}" 2>>"${log}"
}

signed=0
SIGNING_LOG="${STAGE_ROOT}/codesign-attempt.log"
SIGNING_FAILURE=""
for attempt in 1 2 3 4 5 6; do
  : > "${SIGNING_LOG}"
  xattr -cr "${APP_DIR}"
  if sign_app_bundle "${APP_DIR}" "${SIGNING_LOG}"; then
    xattr -cr "${APP_DIR}"
    if codesign --verify --deep --strict "${APP_DIR}" 2>>"${SIGNING_LOG}"; then
      signed=1
      break
    else
      SIGNING_FAILURE="strict staged signature verification"
    fi
  else
    SIGNING_FAILURE="code signing (${SIGN_LABEL})"
  fi
  echo "${SIGNING_FAILURE} failed on attempt ${attempt}; retrying…" >&2
  sleep 0.3
done

if [ "${signed}" -ne 1 ]; then
  echo "error: ${SIGNING_FAILURE:-staged signing} failed after 6 attempts" >&2
  if [ -s "${SIGNING_LOG}" ]; then
    sed 's/^/codesign: /' "${SIGNING_LOG}" >&2
  else
    echo "codesign: no diagnostic output" >&2
  fi
  exit 1
fi
echo "Signed (${SIGN_LABEL}): ${APP_DIR}"

# Confirm the final signature carries com.apple.security.personal-information.calendars
# as boolean true, Info.plist carries a non-empty purpose string, and nested
# Sparkle components do not inherit the calendars entitlement.
verify_calendar_bundle_metadata() {
  local app="$1"
  python3 - "${app}" "${MAS}" <<'PY'
import os, plistlib, subprocess, sys

app = sys.argv[1]
is_mas = sys.argv[2] == "1"

def load_entitlements(target):
    raw = subprocess.check_output(
        ["codesign", "-d", "--entitlements", ":-", target],
        stderr=subprocess.DEVNULL,
    )
    start = raw.find(b"<?xml")
    if start < 0:
        return {}
    return plistlib.loads(raw[start:])

ent = load_entitlements(app)
val = ent.get("com.apple.security.personal-information.calendars")
if type(val) is not bool or val is not True:
    sys.exit(f"error: signed bundle {app} must have com.apple.security.personal-information.calendars = true")

plist_path = os.path.join(app, "Contents", "Info.plist")
with open(plist_path, "rb") as fh:
    info = plistlib.load(fh)
desc = info.get("NSCalendarsFullAccessUsageDescription")
if not isinstance(desc, str) or not desc.strip():
    sys.exit(f"error: {plist_path} must have a non-empty NSCalendarsFullAccessUsageDescription")

if not is_mas:
    sparkle = os.path.join(app, "Contents", "Frameworks", "Sparkle.framework")
    if os.path.isdir(sparkle):
        sparkle_ent = load_entitlements(sparkle)
        if "com.apple.security.personal-information.calendars" in sparkle_ent:
            sys.exit("error: nested Sparkle.framework unexpectedly inherited com.apple.security.personal-information.calendars")
PY
}
verify_calendar_bundle_metadata "${APP_DIR}"

verify_mas_bundle() {
  local app="$1"
  local bin="${app}/Contents/MacOS/${APP_NAME}"
  local plist="${app}/Contents/Info.plist"
  local res="${app}/Contents/Resources"
  local fail=0

  if otool -L "${bin}" | grep -iE 'Sparkle' >&2; then
    echo "error: MAS binary links Sparkle" >&2
    fail=1
  fi
  if nm -u "${bin}" | grep -E 'AXIsProcessTrusted|AXUIElement|IOHIDRequestAccess|IOHIDCheckAccess|IOHIDDeviceOpen|IOHIDDeviceCreate|IOHIDDeviceSetReport|IOHIDDeviceRegisterInputReportCallback|proc_listallpids|proc_pid_rusage|proc_pidinfo' >&2; then
    echo "error: MAS binary references forbidden Accessibility, HID, or process-inspection symbols" >&2
    fail=1
  fi
  if strings "${bin}" | grep -F '/usr/bin/nettop' >&2; then
    echo "error: MAS binary references /usr/bin/nettop" >&2
    fail=1
  fi
  if [ -e "${app}/Contents/Frameworks/Sparkle.framework" ]; then
    echo "error: MAS bundle must not embed Sparkle.framework" >&2
    fail=1
  fi
  if [ -e "${res}/AgentAdapters" ]; then
    echo "error: MAS bundle must not embed AgentAdapters" >&2
    fail=1
  fi
  if [ ! -f "${res}/PrivacyInfo.xcprivacy" ] || ! plutil -lint "${res}/PrivacyInfo.xcprivacy" >/dev/null; then
    echo "error: MAS bundle is missing a valid PrivacyInfo.xcprivacy" >&2
    fail=1
  fi
  if [ ! -d "${res}/en.lproj" ]; then
    echo "error: MAS bundle is missing Resources/en.lproj" >&2
    fail=1
  fi
  if ! plutil -lint "${plist}" >/dev/null; then
    echo "error: MAS Info.plist failed plutil -lint" >&2
    fail=1
  fi
  if grep -E '<key>SU(FeedURL|PublicEDKey|EnableAutomaticChecks|ScheduledCheckInterval|AllowsAutomaticUpdates)</key>' "${plist}" >&2; then
    echo "error: MAS Info.plist must not contain Sparkle SU* keys" >&2
    fail=1
  fi
  for required_key in LSApplicationCategoryType ITSAppUsesNonExemptEncryption CFBundleDevelopmentRegion NSHumanReadableCopyright NSUbiquitousContainers NSCalendarsFullAccessUsageDescription; do
    if ! grep -q "<key>${required_key}</key>" "${plist}"; then
      echo "error: MAS Info.plist is missing required key ${required_key}" >&2
      fail=1
    fi
  done
  if ! python3 - "${app}" "${plist}" <<'PY'
import plistlib, subprocess, sys

app, plist_path = sys.argv[1], sys.argv[2]
with open(plist_path, "rb") as fh:
    info = plistlib.load(fh)
desc = info.get("NSCalendarsFullAccessUsageDescription")
if not isinstance(desc, str) or not desc.strip():
    sys.exit("error: MAS Info.plist must have a non-empty NSCalendarsFullAccessUsageDescription")

raw = subprocess.check_output(
    ["codesign", "-d", "--entitlements", ":-", app],
    stderr=subprocess.DEVNULL,
)
start = raw.find(b"<?xml")
if start < 0:
    sys.exit("error: MAS bundle signature has no XML entitlements plist")
ent = plistlib.loads(raw[start:])
for key in ("com.apple.security.app-sandbox", "com.apple.security.personal-information.calendars"):
    val = ent.get(key)
    if type(val) is not bool or val is not True:
        sys.exit(f"error: MAS bundle signature must have {key} = true")
containers = ent.get("com.apple.developer.icloud-container-identifiers") or []
if "iCloud.com.prabesh.daybook" not in containers:
    sys.exit("error: MAS bundle signature is missing iCloud.com.prabesh.daybook entitlement")
PY
  then
    fail=1
  fi
  if [ "${fail}" -ne 0 ]; then
    exit 1
  fi
  echo "MAS static binary, Info.plist, PrivacyInfo.xcprivacy, and sandbox entitlement checks passed."
}

if [ "${MAS}" -eq 1 ]; then
  verify_mas_bundle "${APP_DIR}"
fi

if [ "${QUICK}" -eq 1 ]; then
  # Kept away from the promoted app, so snapshots can be drawn even when a check fails.
  rm -rf "${PROMOTION_ROOT}/quick-app"
  mkdir -p "${PROMOTION_ROOT}/quick-app"
  ditto "${APP_DIR}" "${PROMOTION_ROOT}/quick-app/${APP_NAME}.app"
fi

if [ "${TEST}" -eq 1 ]; then
  echo
  if [ "${MAS}" -eq 1 ] && [ ! -f "${APP_DIR}/Contents/embedded.provisionprofile" ]; then
    # Locally signed MAS builds without an Apple provisioning profile cannot
    # execute with Apple-restricted `com.apple.developer.icloud-*` entitlements
    # (macOS AMFI SIGKILLs unprovisioned developer keys). Clone the staged app
    # and run `--selftest` under real App Sandbox with all non-restricted
    # sandbox entitlements while leaving the staged MAS bundle untouched.
    SELFTEST_APP_DIR="${STAGE_ROOT}/selftest/${APP_NAME}.app"
    mkdir -p "${STAGE_ROOT}/selftest"
    ditto --noextattr --noqtn "${APP_DIR}" "${SELFTEST_APP_DIR}"
    LOCAL_SB_ENT="${STAGE_ROOT}/selftest-sandbox.entitlements"
    cat > "${LOCAL_SB_ENT}" <<'ENT'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>com.apple.security.app-sandbox</key>
	<true/>
	<key>com.apple.security.device.audio-input</key>
	<true/>
	<key>com.apple.security.personal-information.calendars</key>
	<true/>
	<key>com.apple.security.network.client</key>
	<true/>
	<key>com.apple.security.files.user-selected.read-write</key>
	<true/>
	<key>com.apple.security.files.bookmarks.app-scope</key>
	<true/>
</dict>
</plist>
ENT
    SELFTEST_SIGN_FLAGS=()
    if [ -n "${SIGN_KEYCHAIN}" ]; then
      SELFTEST_SIGN_FLAGS+=(--keychain "${SIGN_KEYCHAIN}")
    fi
    xattr -cr "${SELFTEST_APP_DIR}"
    codesign --force "${SELFTEST_SIGN_FLAGS[@]+"${SELFTEST_SIGN_FLAGS[@]}"}" \
      --entitlements "${LOCAL_SB_ENT}" --sign "${SIGN_IDENTITY}" "${SELFTEST_APP_DIR}" >/dev/null 2>&1
    if [ "${QUICK}" -eq 1 ] && [ -z "${FC_SELFTEST_PART+x}" ]; then
      # Isolate accumulated AppKit work, but run serially in the shared sandbox.
      PARTS=4
      PART_FAILED=0
      for ((part = 1; part <= PARTS; part++)); do
        FC_SELFTEST_PART="${part}/${PARTS}" "${SELFTEST_APP_DIR}/Contents/MacOS/${APP_NAME}" --selftest || PART_FAILED=1
      done
      [ "${PART_FAILED}" -eq 0 ] || exit 1
    else
      "${SELFTEST_APP_DIR}/Contents/MacOS/${APP_NAME}" --selftest
    fi
  elif [ "${QUICK}" -eq 1 ]; then
    # Independent parts of the suite side by side. Each run has its own
    # preferences suite and scratch folders, so they do not meet.
    # Their logs stay outside the staging folder, so a run that is cut off
    # still shows how far each part got.
    PARTS="$(sysctl -n hw.ncpu)"
    PART_PIDS=()
    PART_LOGS="${PROMOTION_ROOT}/quick/parts"
    rm -rf "${PART_LOGS}"
    mkdir -p "${PART_LOGS}"
    for ((part = 1; part <= PARTS; part++)); do
      FC_SELFTEST_PART="${part}/${PARTS}" "${BINARY}" --selftest > "${PART_LOGS}/${part}.log" 2>&1 &
      PART_PIDS+=($!)
    done
    PART_FAILED=0
    for pid in "${PART_PIDS[@]}"; do wait "${pid}" || PART_FAILED=1; done
    cat "${PART_LOGS}"/*.log
    [ "${PART_FAILED}" -eq 0 ] || exit 1
  else
    "${BINARY}" --selftest
  fi
fi

if [ "${CHECK}" -eq 1 ]; then
  SIZE="$(du -h "${BINARY}" | cut -f1 | tr -d ' ')"
  echo "Check succeeded: staged ${APP_DIR} (${SIZE}); local bundle was not promoted."
  exit 0
fi

# One promoter at a time. mkdir is atomic, so two builds cannot both hold it;
# a second build waits its turn.
# ponytail: a build killed with SIGKILL leaves the lock behind; remove it by
# hand when no build is running. Add owner-pid checks if that becomes common.
# ponytail: the lock is per checkout, so two checkouts running --install at
# once can race on /Applications. Lock beside the target if that happens.
mkdir -p "${PROMOTION_ROOT}" "${LOCAL_APP_DIR%/*}"
waited=0
until mkdir "${PROMOTION_LOCK}" 2>/dev/null; do
  if [ "${waited}" -eq 0 ]; then
    echo "Waiting for another build to finish replacing the local app…" >&2
  fi
  if [ "${waited}" -ge 600 ]; then
    echo "error: ${PROMOTION_LOCK} was held for two minutes." >&2
    echo "If no build is running, remove that directory and retry." >&2
    exit 1
  fi
  sleep 0.2
  waited=$((waited + 1))
done
LOCK_HELD=1

# Move the staged app next to the local one so the swap is a same-volume
# rename, and verify it there before anything is replaced. /Applications
# is on the same data volume as a checkout in the home folder.
mv "${APP_DIR}" "${CANDIDATE_APP_DIR}"
codesign --verify "${CANDIDATE_APP_DIR}"

if [ -e "${LOCAL_APP_DIR}" ]; then
  mv "${LOCAL_APP_DIR}" "${BACKUP_APP_DIR}"
fi
if ! mv "${CANDIDATE_APP_DIR}" "${LOCAL_APP_DIR}" \
    || ! codesign --verify "${LOCAL_APP_DIR}"; then
  echo "error: could not replace the local app with the verified build" >&2
  rm -rf "${LOCAL_APP_DIR}"
  exit 1
fi
rm -rf "${BACKUP_APP_DIR}"

LOCAL_BINARY="${LOCAL_APP_DIR}/Contents/MacOS/${APP_NAME}"
SIZE="$(du -h "${LOCAL_BINARY}" | cut -f1 | tr -d ' ')"
echo "Binary: ${LOCAL_BINARY} (${SIZE})"
echo "Build succeeded: ${LOCAL_APP_DIR}"

# The app itself, from any folder: a process named for it that is not one
# of its own test runs. Searching command lines instead matched other
# builds' compilers, whose arguments hold the same path, so a relaunch
# quit the app and then refused to open the new one.
app_pids() {
  for pid in $(pgrep -x "${APP_NAME}"); do
    case "$(ps -o args= -p "${pid}" 2>/dev/null)" in
      *--selftest*|*--snapshot*|*--gallery*|*--fixture-window*) ;;
      *) echo "${pid}" ;;
    esac
  done
}
# The bundle a running copy was opened from. A quarantined bundle runs
# translocated, from …/AppTranslocation/<UUID>/d/Daybook.app, and the
# read-only mount at …/<UUID> names the bundle it stands for. The checkout's
# own app is one: iCloud quarantines it again after this script clears it.
app_origin() {
  bundle="$(ps -o args= -p "$1" 2>/dev/null)"
  bundle="${bundle%%/Contents/MacOS/${APP_NAME}*}"
  case "${bundle}" in
    */AppTranslocation/*/d/"${APP_NAME}.app")
      mountpoint="${bundle%/d/${APP_NAME}.app}"
      bundle="$(mount | grep -F " on ${mountpoint} (nullfs" || true)"
      bundle="${bundle%% on "${mountpoint}" (*}" ;;
  esac
  echo "${bundle}"
}
local_app_running() {
  for pid in $(app_pids); do
    [ "$(app_origin "${pid}")" = "${LOCAL_APP_DIR}" ] && return 0
  done
  return 1
}

# A copy started from this folder is still running from the files the swap
# just deleted. macOS can no longer find its path, so turning on Open at
# login fails with "Invalid argument". Finish the swap the way --run does.
if [ "${RUN}" -eq 0 ] && local_app_running; then
  echo "Relaunching ${APP_NAME}: the copy running from here was just replaced."
  RUN=1
fi

if [ "${RUN}" -eq 1 ]; then
  # A checkout under an iCloud-synced folder is re-quarantined after this
  # script's own xattr -cr, and Launch Services then runs a translocated,
  # read-only copy at a random path, stale after the next build (app_origin
  # traces it back here). This is our own build product. Strip it again at
  # the last moment, right before opening.
  xattr -dr com.apple.quarantine "${LOCAL_APP_DIR}" 2>/dev/null || true
  # `open` on a running app only brings it forward: the old process keeps
  # its old code while the new binary sits unused on disk. Quit any running
  # copy, from any folder, the ordinary way so it saves on the way out.
  # Right after a build the Mac is loaded, and one quit event can arrive late
  # or not at all (twice on 11 October 2026), so ask again every 2 s. Each
  # ask runs in the background: osascript waits up to 2 min for a reply.
  for i in $(seq 1 300); do
    [ -z "$(app_pids)" ] && break
    if [ $((i % 20)) -eq 1 ]; then
      osascript -e "quit app id \"${BUNDLE_ID}\"" >/dev/null 2>&1 &
    fi
    sleep 0.1
  done
  if [ -n "$(app_pids)" ]; then
    echo "error: a running ${APP_NAME} did not quit within 30s; quit it, then run again" >&2
    exit 1
  fi
  # Launch Services can drop an open that lands while the quit copy is still
  # being torn down, and `open` reports success either way: wait for the new
  # process, and ask once more if none appears.
  launched=0
  for attempt in 1 2; do
    open "${LOCAL_APP_DIR}"
    for _ in $(seq 1 50); do
      if local_app_running; then launched=1; break; fi
      sleep 0.1
    done
    [ "${launched}" -eq 1 ] && break
  done
  if [ "${launched}" -ne 1 ]; then
    echo "error: ${APP_NAME} did not start; open it from ${LOCAL_APP_DIR}" >&2
    exit 1
  fi
  echo "Launched ${APP_NAME}."
fi
