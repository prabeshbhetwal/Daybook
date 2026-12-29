#!/bin/bash
# Verifies that a built Daybook.app carries a strict, non-adhoc code signature
# with a stable designated requirement (certificate-pinned or Apple Developer ID)
# so macOS TCC preserves Input Monitoring and Accessibility across Sparkle updates.
set -euo pipefail

APP="${1:-}"
BUNDLE_ID="com.prabesh.daybook"

if [ -z "${APP}" ] || [ ! -d "${APP}" ]; then
  echo "usage: $0 <path/to/Daybook.app>" >&2
  exit 2
fi

fail() { echo "error: $*" >&2; exit 1; }

codesign --verify --deep --strict "${APP}" \
  || fail "${APP} failed strict deep code-signature verification"

INFO="$(codesign -dvv -r - "${APP}" 2>&1)"

echo "${INFO}" | grep -q "^Identifier=${BUNDLE_ID}$" \
  || fail "${APP} does not carry Identifier=${BUNDLE_ID}"

if echo "${INFO}" | grep -q "^Signature=adhoc$" \
   || echo "${INFO}" | grep -q "designated => cdhash "; then
  fail "${APP} is ad-hoc signed (designated => cdhash). Ad-hoc releases reset macOS Input Monitoring and Accessibility on every update. Run scripts/setup-local-signing.sh once (or set DAYBOOK_SIGN_IDENTITY to a Developer ID Application certificate) and rebuild."
fi

DR_LINE="$(echo "${INFO}" | grep -E '^#? ?designated => ' | head -1 || true)"
[ -n "${DR_LINE}" ] || fail "could not read designated requirement for ${APP}"

if ! echo "${DR_LINE}" | grep -q "identifier \"${BUNDLE_ID}\""; then
  fail "designated requirement does not pin ${BUNDLE_ID}: ${DR_LINE}"
fi

if [ -n "${DAYBOOK_EXPECTED_CERT_SHA1:-}" ]; then
  EXPECTED="$(echo "${DAYBOOK_EXPECTED_CERT_SHA1}" | tr '[:upper:]' '[:lower:]')"
  codesign --verify --deep --strict \
    -R "=identifier \"${BUNDLE_ID}\" and certificate leaf = H\"${EXPECTED}\"" \
    "${APP}" \
    || fail "${APP} was not signed by expected certificate SHA-1 ${EXPECTED}"
fi

AUTHORITY="$(echo "${INFO}" | grep '^Authority=' | head -1 | sed 's/^Authority=//' || true)"
python3 - "${APP}" <<'PY' || fail "${APP} failed calendar entitlement or Info.plist verification"
import os, plistlib, subprocess, sys

app = sys.argv[1]
raw = subprocess.check_output(
    ["codesign", "-d", "--entitlements", ":-", app],
    stderr=subprocess.DEVNULL,
)
start = raw.find(b"<?xml")
if start < 0:
    sys.exit("missing XML entitlements plist in signature")
ent = plistlib.loads(raw[start:])
val = ent.get("com.apple.security.personal-information.calendars")
if type(val) is not bool or val is not True:
    sys.exit("com.apple.security.personal-information.calendars must be boolean true")
plist_path = os.path.join(app, "Contents", "Info.plist")
with open(plist_path, "rb") as fh:
    info = plistlib.load(fh)
desc = info.get("NSCalendarsFullAccessUsageDescription")
if not isinstance(desc, str) or not desc.strip():
    sys.exit("NSCalendarsFullAccessUsageDescription must be a non-empty string")
PY
echo "Verified persistent signature: ${AUTHORITY:-unknown}"
echo "  ${DR_LINE}"
