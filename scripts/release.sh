#!/bin/bash
# Publishes a Daybook release that installed copies update to:
#
#   scripts/release.sh 1.1.0             raise the version, test, build, sign,
#                                        tag, merge through a PR and upload to GitHub Releases
#   scripts/release.sh 1.1.0 --dry-run   everything up to the upload, then puts
#                                        build.sh back and publishes nothing
#   scripts/release.sh 1.1.0 --prebuilt  sign and publish the app GitHub built from
#                                        this main commit; compiles nothing here
#
# --prebuilt is for a Mac without the room or power to build. The version is
# raised in a pull request first; merging it runs .github/workflows/release-build.yml.
# Only signing needs this Mac, because the keys never leave its Keychain.
# --dry-run works with it too.
#
# The update is signed with the EdDSA key in the login Keychain (account
# Daybook); installed copies accept only updates signed by it. The
# feed (appcast.xml) is uploaded with each release, and the app reads the
# latest one from releases/latest/download/appcast.xml. Daybook.dmg, for a
# first install, goes up beside it, so releases/latest/download/Daybook.dmg
# is always the newest.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"

REPO="prabeshbhetwal/Daybook"
KEY_ACCOUNT="Daybook"
APP_NAME="Daybook"

VERSION="${1:-}"
DRY_RUN=0
PREBUILT=0
if [ "$#" -gt 0 ]; then shift; fi
for option in "$@"; do
  case "${option}" in
    --dry-run) DRY_RUN=1 ;;
    --prebuilt) PREBUILT=1 ;;
    # Anything else is a mistake, never a quiet real release: "--dryrun"
    # once fell through to commit, tag, push and publish.
    *) echo "usage: $0 <major.minor.patch> [--prebuilt] [--dry-run]" >&2; exit 2 ;;
  esac
done
if ! [[ "${VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "usage: $0 <major.minor.patch> [--prebuilt] [--dry-run]" >&2
  exit 2
fi

fail() { echo "error: $*" >&2; exit 1; }

# What is released is what is committed on main, and nothing else.
[ "$(git rev-parse --abbrev-ref HEAD)" = "main" ] || [ "${DRY_RUN}" -eq 1 ] || fail "release from main"
[ -z "$(git status --porcelain)" ] || fail "commit or set aside your changes first"
git rev-parse -q --verify "refs/tags/v${VERSION}" >/dev/null && fail "v${VERSION} is already tagged"
if [ "${DRY_RUN}" -eq 0 ]; then
  # Installed copies fetch the feed without credentials: a private repo
  # serves them nothing.
  [ "$(gh repo view "${REPO}" --json visibility --jq .visibility)" = "PUBLIC" ] \
    || fail "${REPO} is private, so installed copies could not download this release"
  # A push that would be refused must fail here, before anything is
  # committed or tagged, not after.
  git fetch -q origin main
  [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] \
    || fail "local main and origin/main differ; pull or push first"
fi

CURRENT_VERSION="$(sed -n 's/^APP_VERSION="\(.*\)"$/\1/p' build.sh)"
CURRENT_BUILD="$(sed -n 's/^APP_BUILD="\(.*\)"$/\1/p' build.sh)"
[ -n "${CURRENT_VERSION}" ] && [ -n "${CURRENT_BUILD}" ] || fail "build.sh has no APP_VERSION/APP_BUILD"
if [ "${PREBUILT}" -eq 1 ]; then
  [ "${CURRENT_VERSION}" = "${VERSION}" ] \
    || fail "build.sh says ${CURRENT_VERSION}; raise it to ${VERSION} in a pull request first"
  LAST_TAG="$(git describe --tags --abbrev=0 --match 'v*')"
  LAST_BUILD="$(git show "${LAST_TAG}:build.sh" | sed -n 's/^APP_BUILD="\(.*\)"$/\1/p')"
  [ "${CURRENT_BUILD}" -gt "${LAST_BUILD}" ] \
    || fail "build ${CURRENT_BUILD} is not newer than ${LAST_TAG}'s ${LAST_BUILD}"
elif [ "$(printf '%s\n%s\n' "${CURRENT_VERSION}" "${VERSION}" | sort -V | tail -1)" != "${VERSION}" ] \
   || [ "${CURRENT_VERSION}" = "${VERSION}" ]; then
  fail "${VERSION} is not newer than ${CURRENT_VERSION}"
fi
# The updater compares build numbers: each release's must be larger.
NEW_BUILD=$((CURRENT_BUILD + 1 - PREBUILT))

SPARKLE="$(scripts/fetch-sparkle.sh)"
PUBLIC_KEY="$(sed -n 's/^UPDATE_PUBLIC_KEY="\(.*\)"$/\1/p' build.sh)"
KEYCHAIN_KEY="$("${SPARKLE}/bin/generate_keys" --account "${KEY_ACCOUNT}" -p 2>/dev/null | tail -1)"
[ "${KEYCHAIN_KEY}" = "${PUBLIC_KEY}" ] \
  || fail "the Keychain key (account ${KEY_ACCOUNT}) does not match UPDATE_PUBLIC_KEY in build.sh"

# Fail fast before building if no persistent code-signing identity is present:
# ad-hoc releases change the binary's CDHash every build and reset macOS Input
# Monitoring and Accessibility permissions on every user update.
if [ "${DAYBOOK_ALLOW_ADHOC_RELEASE:-0}" -ne 1 ]; then
  HAS_PERSISTENT_SIGNER=0
  DAYBOOK_SIGN_KEYCHAIN="${HOME}/Library/Keychains/daybook-signing.keychain-db"
  if [ -n "${DAYBOOK_SIGN_IDENTITY:-}" ] && [ "${DAYBOOK_SIGN_IDENTITY}" != "-" ]; then
    HAS_PERSISTENT_SIGNER=1
  elif security find-identity -v -p codesigning 2>/dev/null | grep -q '"Developer ID Application:'; then
    HAS_PERSISTENT_SIGNER=1
  elif [ -f "${DAYBOOK_SIGN_KEYCHAIN}" ] \
       && security find-identity -p codesigning "${DAYBOOK_SIGN_KEYCHAIN}" 2>/dev/null | grep -q "\"${DAYBOOK_LOCAL_CERT_NAME:-Daybook Local Signing}\""; then
    HAS_PERSISTENT_SIGNER=1
  elif security find-identity -p codesigning 2>/dev/null | grep -q "\"${DAYBOOK_LOCAL_CERT_NAME:-Daybook Local Signing}\""; then
    HAS_PERSISTENT_SIGNER=1
  fi
  [ "${HAS_PERSISTENT_SIGNER}" -eq 1 ] \
    || fail "no persistent code-signing identity found in Keychain. Run scripts/setup-local-signing.sh once (or install an Apple Developer ID Application certificate) so updates preserve macOS Accessibility and Input Monitoring permissions."
fi

# Require curated user-facing release notes BEFORE building and signing so a
# release can never accidentally publish raw commit subjects or placeholder text.
if [ -n "${RELEASE_NOTES_FILE:-}" ]; then
  python3 "${ROOT}/scripts/release-notes.py" --validate-file "${RELEASE_NOTES_FILE}" \
    || fail "RELEASE_NOTES_FILE failed release-notes validation"
else
  python3 "${ROOT}/scripts/release-notes.py" --check "${VERSION}" --changelog "${ROOT}/CHANGELOG.md" \
    || fail "add a curated '## [${VERSION}]' entry to CHANGELOG.md (or pass RELEASE_NOTES_FILE) before releasing"
fi

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/${APP_NAME}-release.XXXXXX")"
cp build.sh "${STAGE}/build.sh.before"
# Before the release commit, a stop puts build.sh back. After it, the
# commit is the truth: build.sh is left as committed, and the signed zip and
# feed are kept in .build/release-<version>/ so the upload can be retried.
COMMITTED=0
restore_build_script() {
  if [ "${COMMITTED}" -eq 0 ]; then
    cp "${STAGE}/build.sh.before" build.sh
  elif [ "${PUBLISHED:-0}" -ne 1 ]; then
    echo "error: the release commit and tag exist, but publishing did not finish." >&2
    echo "Kept: ${KEEP}. To finish, once the version commit is on main:" >&2
    echo "  git push origin v${VERSION}" >&2
    echo "  gh release create v${VERSION} ${KEEP}/${ZIP_NAME} ${KEEP}/${DMG_NAME} ${KEEP}/appcast.xml --repo ${REPO} --title \"${APP_NAME} ${VERSION}\" --notes-file ${KEEP}/notes.md" >&2
  fi
  rm -rf "${STAGE}"
}
trap restore_build_script EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

if [ "${PREBUILT}" -eq 1 ]; then
  # Built by a push to main, from exactly this commit: a pull request's build,
  # which anyone could propose, is never signed.
  COMMIT="$(git rev-parse HEAD)"
  RUN_ID="$(gh run list --repo "${REPO}" --workflow release-build.yml --event push --branch main \
    --commit "${COMMIT}" --status success --limit 1 --json databaseId --jq '.[0].databaseId // empty')"
  [ -n "${RUN_ID}" ] || fail "GitHub has no finished release build of ${COMMIT}"
  echo "Releasing ${VERSION} (build ${NEW_BUILD}) from GitHub's build ${RUN_ID}…"
  gh run download "${RUN_ID}" --repo "${REPO}" --name "${APP_NAME}-release" --dir "${STAGE}/github"
  ditto -x -k "${STAGE}/github/${APP_NAME}.zip" "${STAGE}/github"
  DAYBOOK_PREBUILT_APP="${STAGE}/github/${APP_NAME}.app" ./build.sh --release
else
echo "Releasing ${VERSION} (build ${NEW_BUILD}) after ${CURRENT_VERSION} (build ${CURRENT_BUILD})…"
sed -i '' -e "s/^APP_VERSION=\".*\"$/APP_VERSION=\"${VERSION}\"/" \
          -e "s/^APP_BUILD=\".*\"$/APP_BUILD=\"${NEW_BUILD}\"/" build.sh

# Every self-test passes first, then build the clean shipping bundle without
# verification, snapshot, gallery, or fixture code.
./build.sh --check
./build.sh --release
fi

# Signed and checked in a plain folder: a synced checkout tags files with
# attributes that strict verification rejects.
APP="${STAGE}/${APP_NAME}.app"
ditto "${ROOT}/${APP_NAME}.app" "${APP}"
xattr -cr "${APP}"
if [ "${DAYBOOK_ALLOW_ADHOC_RELEASE:-0}" -eq 1 ]; then
  codesign --verify --deep --strict "${APP}"
else
  "${ROOT}/scripts/verify-release-signature.sh" "${APP}"
fi
BUILT_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP}/Contents/Info.plist")"
BUILT_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "${APP}/Contents/Info.plist")"
[ "${BUILT_VERSION}" = "${VERSION}" ] && [ "${BUILT_BUILD}" = "${NEW_BUILD}" ] \
  || fail "the built app says ${BUILT_VERSION} (${BUILT_BUILD}), not ${VERSION} (${NEW_BUILD})"
# README, the support page and the release text all say Apple silicon only.
BUILT_ARCHS="$(lipo -archs "${APP}/Contents/MacOS/${APP_NAME}")"
[ "${BUILT_ARCHS}" = "arm64" ] || fail "the built app is for '${BUILT_ARCHS}', not Apple silicon (arm64) alone"

ZIP_NAME="${APP_NAME}-${VERSION}.zip"
ZIP="${STAGE}/${ZIP_NAME}"
ditto -c -k --norsrc --noextattr --keepParent "${APP}" "${ZIP}"
# `sparkle:edSignature="…" length="…"`, for the feed's enclosure.
SIGNATURE="$("${SPARKLE}/bin/sign_update" --account "${KEY_ACCOUNT}" "${ZIP}")"
"${SPARKLE}/bin/sign_update" --account "${KEY_ACCOUNT}" --verify "${ZIP}" \
  "$(echo "${SIGNATURE}" | sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p')" >/dev/null \
  || fail "the update's signature did not verify"

# A first install: the app beside a link to /Applications, to drag across.
# Updates still come as the signed zip above. The name has no version so
# the latest release's download link never changes.
DMG_NAME="${APP_NAME}.dmg"
DMG="${STAGE}/${DMG_NAME}"
mkdir "${STAGE}/dmg"
ditto "${APP}" "${STAGE}/dmg/${APP_NAME}.app"
ln -s /Applications "${STAGE}/dmg/Applications"
hdiutil create -quiet -volname "${APP_NAME} ${VERSION}" -srcfolder "${STAGE}/dmg" \
  -fs HFS+ -format UDZO "${DMG}"
hdiutil verify -quiet "${DMG}" || fail "the disk image did not verify"

# Release notes: curated user-facing Markdown from CHANGELOG.md (or an explicit
# RELEASE_NOTES_FILE override). Never dumps raw commit logs or generic fallbacks
# into the in-app update window or GitHub Release body.
NOTES="${STAGE}/notes.md"
if [ -n "${RELEASE_NOTES_FILE:-}" ]; then
  [ -s "${RELEASE_NOTES_FILE}" ] || fail "RELEASE_NOTES_FILE is empty or missing"
  cp "${RELEASE_NOTES_FILE}" "${NOTES}"
  NOTES_HTML="$(python3 "${ROOT}/scripts/notes-to-html.py" "${NOTES}")"
else
  python3 "${ROOT}/scripts/release-notes.py" --version "${VERSION}" --format markdown \
    --changelog "${ROOT}/CHANGELOG.md" > "${NOTES}"
  NOTES_HTML="$(python3 "${ROOT}/scripts/release-notes.py" --version "${VERSION}" --format html \
    --changelog "${ROOT}/CHANGELOG.md")"
fi
# For someone downloading from the release page. Added after NOTES_HTML, so the
# update window, shown only to people already running Daybook, leaves it out.
cat >> "${NOTES}" <<NOTE

---

For a new install: Daybook needs a Mac with Apple silicon and macOS 14 or later. It is not notarised by Apple, so macOS stops it the first time you open it. [How to open it](https://github.com/${REPO}#install-and-update).
NOTE

cat > "${STAGE}/appcast.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>${APP_NAME}</title>
    <link>https://github.com/${REPO}</link>
    <description>Updates for ${APP_NAME}</description>
    <language>en</language>
    <item>
      <title>${APP_NAME} ${VERSION}</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>${NEW_BUILD}</sparkle:version>
      <sparkle:shortVersionString>${VERSION}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <description><![CDATA[${NOTES_HTML}]]></description>
      <enclosure url="https://github.com/${REPO}/releases/download/v${VERSION}/${ZIP_NAME}"
                 ${SIGNATURE}
                 type="application/octet-stream"/>
    </item>
  </channel>
</rss>
XML

if [ "${DRY_RUN}" -eq 1 ]; then
  OUT="${ROOT}/.build/release-dry-run"
  rm -rf "${OUT}" && mkdir -p "${OUT}"
  cp "${ZIP}" "${DMG}" "${STAGE}/appcast.xml" "${NOTES}" "${OUT}/"
  echo "Dry run: nothing committed, tagged or uploaded. build.sh is back to ${CURRENT_VERSION}."
  echo "Artifacts: ${OUT}"
  exit 0
fi

KEEP="${ROOT}/.build/release-${VERSION}"
rm -rf "${KEEP}" && mkdir -p "${KEEP}"
cp "${ZIP}" "${DMG}" "${STAGE}/appcast.xml" "${NOTES}" "${KEEP}/"

if [ "${PREBUILT}" -eq 0 ]; then
  git add build.sh
  git commit -q -m "Version ${VERSION}"
fi
git tag -a "v${VERSION}" -m "${APP_NAME} ${VERSION}"
COMMITTED=1
if [ "${PREBUILT}" -eq 0 ]; then
# main takes changes only through a pull request that passes the required
# check, so the version commit goes the same way, and nothing is published
# until it has merged.
BRANCH="release/v${VERSION}"
git push -q origin "HEAD:refs/heads/${BRANCH}"
PR_URL="$(gh pr create --repo "${REPO}" --base main --head "${BRANCH}" \
  --title "Version ${VERSION}" --body "Raises the version to ${VERSION} (build ${NEW_BUILD}) for its release.")"
echo "Waiting for the required check on ${PR_URL}…"
# The required check is listed only once it starts, after the jobs it
# waits on, so poll for it rather than guess how long that takes.
DEADLINE=$((SECONDS + 7200))
# `gh` exits nonzero while none is listed, so read its words, not its status.
while [[ "$(gh pr checks "${PR_URL}" --required 2>&1 || true)" == *"no required checks reported"* ]]; do
  (( SECONDS < DEADLINE )) || fail "the required check never started on ${PR_URL}"
  sleep 15
done
gh pr checks "${PR_URL}" --required --watch --fail-fast >/dev/null \
  || fail "the required check did not pass on ${PR_URL}"
gh pr merge "${PR_URL}" --merge --delete-branch
fi
git push origin "v${VERSION}"
gh release create "v${VERSION}" "${KEEP}/${ZIP_NAME}" "${KEEP}/${DMG_NAME}" "${KEEP}/appcast.xml" \
  --repo "${REPO}" --title "${APP_NAME} ${VERSION}" --notes-file "${KEEP}/notes.md"
PUBLISHED=1
git fetch -q origin main && git merge -q --ff-only origin/main \
  || echo "warning: local main did not fast-forward to origin/main; pull it" >&2

# What installed copies will read, read the way they read it.
FEED="https://github.com/${REPO}/releases/latest/download/appcast.xml"
curl -fsSL "${FEED}" | grep -q "<sparkle:version>${NEW_BUILD}</sparkle:version>" \
  || echo "warning: ${FEED} does not list build ${NEW_BUILD} yet; GitHub may still be caching" >&2
echo "Released ${APP_NAME} ${VERSION}: https://github.com/${REPO}/releases/tag/v${VERSION}"
