#!/bin/bash
# Publishes a Daybook release that installed copies update to:
#
#   scripts/release.sh 1.1.0             raise the version, test, build, sign,
#                                        tag, merge through a PR and upload to GitHub Releases
#   scripts/release.sh 1.1.0 --dry-run   everything up to the upload, then puts
#                                        build.sh back and publishes nothing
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
case "${2:-}" in
  "") ;;
  --dry-run) DRY_RUN=1 ;;
  # Anything else is a mistake, never a quiet real release: "--dryrun"
  # once fell through to commit, tag, push and publish.
  *) echo "usage: $0 <major.minor.patch> [--dry-run]" >&2; exit 2 ;;
esac
if ! [[ "${VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || [ "$#" -gt 2 ]; then
  echo "usage: $0 <major.minor.patch> [--dry-run]" >&2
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
if [ "$(printf '%s\n%s\n' "${CURRENT_VERSION}" "${VERSION}" | sort -V | tail -1)" != "${VERSION}" ] \
   || [ "${CURRENT_VERSION}" = "${VERSION}" ]; then
  fail "${VERSION} is not newer than ${CURRENT_VERSION}"
fi
# The updater compares build numbers: each release's must be larger.
NEW_BUILD=$((CURRENT_BUILD + 1))

SPARKLE="$(scripts/fetch-sparkle.sh)"
PUBLIC_KEY="$(sed -n 's/^UPDATE_PUBLIC_KEY="\(.*\)"$/\1/p' build.sh)"
KEYCHAIN_KEY="$("${SPARKLE}/bin/generate_keys" --account "${KEY_ACCOUNT}" -p 2>/dev/null | tail -1)"
[ "${KEYCHAIN_KEY}" = "${PUBLIC_KEY}" ] \
  || fail "the Keychain key (account ${KEY_ACCOUNT}) does not match UPDATE_PUBLIC_KEY in build.sh"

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
    echo "Kept: ${KEEP}. To finish, once release/v${VERSION} has merged into main:" >&2
    echo "  git push origin v${VERSION}" >&2
    echo "  gh release create v${VERSION} ${KEEP}/${ZIP_NAME} ${KEEP}/${DMG_NAME} ${KEEP}/appcast.xml --repo ${REPO} --title \"${APP_NAME} ${VERSION}\" --notes-file ${KEEP}/notes.md" >&2
  fi
  rm -rf "${STAGE}"
}
trap restore_build_script EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

echo "Releasing ${VERSION} (build ${NEW_BUILD}) after ${CURRENT_VERSION} (build ${CURRENT_BUILD})…"
sed -i '' -e "s/^APP_VERSION=\".*\"$/APP_VERSION=\"${VERSION}\"/" \
          -e "s/^APP_BUILD=\".*\"$/APP_BUILD=\"${NEW_BUILD}\"/" build.sh

# Every self-test passes first, then build the clean shipping bundle without
# verification, snapshot, gallery, or fixture code.
./build.sh --check
./build.sh --release

# Signed and checked in a plain folder: a synced checkout tags files with
# attributes that strict verification rejects.
APP="${STAGE}/${APP_NAME}.app"
ditto "${ROOT}/${APP_NAME}.app" "${APP}"
xattr -cr "${APP}"
codesign --verify --deep --strict "${APP}"
BUILT_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP}/Contents/Info.plist")"
BUILT_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "${APP}/Contents/Info.plist")"
[ "${BUILT_VERSION}" = "${VERSION}" ] && [ "${BUILT_BUILD}" = "${NEW_BUILD}" ] \
  || fail "the built app says ${BUILT_VERSION} (${BUILT_BUILD}), not ${VERSION} (${NEW_BUILD})"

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

# Release notes: the commit subjects since the last release (the last 20
# for the first one, rather than the project's whole history). Every user
# reads them in the update window, so only commits that change the app
# count: docs, tooling and checks change nothing a user sees.
LAST_TAG="$(git describe --tags --abbrev=0 --match 'v*' 2>/dev/null || true)"
if [ -n "${LAST_TAG}" ]; then RANGE=("${LAST_TAG}..HEAD"); else RANGE=(-n 20); fi
SUBJECTS="${STAGE}/subjects.txt"
git log --no-merges --pretty='%s' "${RANGE[@]}" -- Sources Assets \
    ':(exclude)Sources/Verification' ':(exclude)Sources/SelfTest.swift' \
  | grep -v '^Version [0-9]' > "${SUBJECTS}" || true
NOTES="${STAGE}/notes.md"
if [ -n "${RELEASE_NOTES_FILE:-}" ]; then
  # RELEASE_NOTES_FILE is hand-written Markdown (headings, bullets, numbered
  # items, **bold**) that replaces the commit subjects, for a release whose
  # subjects repeat each other or describe internal fix rounds. It is the
  # GitHub release body as written and becomes HTML in the update window.
  [ -s "${RELEASE_NOTES_FILE}" ] || fail "RELEASE_NOTES_FILE is empty or missing"
  cp "${RELEASE_NOTES_FILE}" "${NOTES}"
  NOTES_HTML="$(python3 "${ROOT}/scripts/notes-to-html.py" "${NOTES}")"
else
  [ -s "${SUBJECTS}" ] || echo "Improvements and fixes" > "${SUBJECTS}"
  {
    echo "## What's new in ${VERSION}"
    echo
    sed 's/^/- /' "${SUBJECTS}"
  } > "${NOTES}"
  NOTES_HTML="<ul>$(sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' \
                  -e 's/^/<li>/' -e 's/$/<\/li>/' "${SUBJECTS}" | tr -d '\n')</ul>"
fi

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

git add build.sh
git commit -q -m "Version ${VERSION}"
git tag -a "v${VERSION}" -m "${APP_NAME} ${VERSION}"
COMMITTED=1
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
DEADLINE=$((SECONDS + 1800))
# `gh` exits nonzero while none is listed, so read its words, not its status.
while [[ "$(gh pr checks "${PR_URL}" --required 2>&1 || true)" == *"no required checks reported"* ]]; do
  (( SECONDS < DEADLINE )) || fail "the required check never started on ${PR_URL}"
  sleep 15
done
gh pr checks "${PR_URL}" --required --watch --fail-fast >/dev/null \
  || fail "the required check did not pass on ${PR_URL}"
gh pr merge "${PR_URL}" --merge --delete-branch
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
