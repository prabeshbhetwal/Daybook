#!/bin/bash
# Creates a persistent self-signed code-signing certificate ("Daybook Local Signing")
# in a dedicated macOS keychain (`~/Library/Keychains/daybook-signing.keychain-db`)
# with an explicit codesign partition list so headless builds and Sparkle releases
# sign cleanly with zero Keychain GUI prompts.
#
# Why this matters: ad-hoc signing (`codesign --sign -`) changes the binary's CDHash
# on every rebuild, causing macOS TCC to silently block Input Monitoring (MX Master 4
# haptics) and Accessibility (Site signal) after every update. A persistent identity
# keeps the designated requirement (`identifier "com.prabesh.daybook" and certificate
# leaf = H"..."`) identical across updates so macOS preserves grants.
set -euo pipefail

CERT_NAME="${DAYBOOK_LOCAL_CERT_NAME:-Daybook Local Signing}"
SIGN_KEYCHAIN="${HOME}/Library/Keychains/daybook-signing.keychain-db"
LOGIN_KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"
PASS_SERVICE="daybook-signing-keychain"
PASS_ACCOUNT="Daybook"

if [ "$(uname -s)" != "Darwin" ]; then
  echo "error: this script must be run on macOS." >&2
  exit 1
fi

ensure_in_search_list() {
  local current=()
  local line cleaned found=0
  while IFS= read -r line; do
    cleaned="$(echo "${line}" | sed 's/^[[:space:]]*"\(.*\)"[[:space:]]*$/\1/')"
    [ -n "${cleaned}" ] || continue
    current+=("${cleaned}")
    if [ "${cleaned}" = "${SIGN_KEYCHAIN}" ]; then found=1; fi
  done < <(security list-keychains -d user)
  if [ "${found}" -eq 0 ]; then
    security list-keychains -d user -s "${current[@]}" "${SIGN_KEYCHAIN}"
  fi
}

if [ -f "${SIGN_KEYCHAIN}" ]; then
  ensure_in_search_list
  if kc_pass="$(security find-generic-password -a "${PASS_ACCOUNT}" -s "${PASS_SERVICE}" -w "${LOGIN_KEYCHAIN}" 2>/dev/null)"; then
    security unlock-keychain -p "${kc_pass}" "${SIGN_KEYCHAIN}" >/dev/null 2>&1 || true
  fi
  existing_sha="$(security find-identity -p codesigning "${SIGN_KEYCHAIN}" 2>/dev/null \
    | sed -n "s/^[[:space:]]*[0-9][0-9]*)[[:space:]]*\([0-9A-Fa-f]\{40\}\)[[:space:]]*\"${CERT_NAME}\".*/\1/p" \
    | head -1 || true)"
  if [ -n "${existing_sha}" ]; then
    echo "Persistent signing identity already exists:"
    echo "  Keychain: ${SIGN_KEYCHAIN}"
    echo "  Name:     ${CERT_NAME}"
    echo "  SHA-1:    ${existing_sha}"
    echo "  DR:       identifier \"com.prabesh.daybook\" and certificate leaf = H\"$(echo "${existing_sha}" | tr '[:upper:]' '[:lower:]')\""
    exit 0
  fi
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/daybook-cert.XXXXXX")"
trap 'rm -rf "${TMP}"' EXIT

OPENSSL="/usr/bin/openssl"
[ -x "${OPENSSL}" ] || OPENSSL="$(command -v openssl)"

KC_PASS="$("${OPENSSL}" rand -hex 24)"
P12_PASS="$("${OPENSSL}" rand -hex 16)"

cat > "${TMP}/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = codesign_ext
prompt = no

[dn]
CN = ${CERT_NAME}

[codesign_ext]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
EOF

"${OPENSSL}" req -x509 -newkey rsa:2048 -nodes \
  -keyout "${TMP}/key.pem" \
  -out "${TMP}/cert.pem" \
  -days 3650 \
  -sha256 \
  -config "${TMP}/cert.cnf" >/dev/null 2>&1

PKCS12_ARGS=(-export -out "${TMP}/identity.p12" -inkey "${TMP}/key.pem" -in "${TMP}/cert.pem" -name "${CERT_NAME}" -passout "pass:${P12_PASS}")
if "${OPENSSL}" pkcs12 -help 2>&1 | grep -q -- '-legacy'; then
  PKCS12_ARGS+=(-legacy)
fi
"${OPENSSL}" pkcs12 "${PKCS12_ARGS[@]}"

if [ -f "${SIGN_KEYCHAIN}" ]; then
  security delete-keychain "${SIGN_KEYCHAIN}" >/dev/null 2>&1 || rm -f "${SIGN_KEYCHAIN}"
fi
security create-keychain -p "${KC_PASS}" "${SIGN_KEYCHAIN}"
security set-keychain-settings "${SIGN_KEYCHAIN}"
security unlock-keychain -p "${KC_PASS}" "${SIGN_KEYCHAIN}"

security import "${TMP}/identity.p12" \
  -k "${SIGN_KEYCHAIN}" \
  -P "${P12_PASS}" \
  -T /usr/bin/codesign \
  -T /usr/bin/security >/dev/null

# Grant non-interactive codesign access so local & remote builds never hang on SecurityAgent.
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "${KC_PASS}" "${SIGN_KEYCHAIN}" >/dev/null

# Store the dedicated keychain password in the login Keychain so build.sh can
# unlock it silently after reboots without storing any secret in the repo.
security add-generic-password -U \
  -a "${PASS_ACCOUNT}" \
  -s "${PASS_SERVICE}" \
  -w "${KC_PASS}" \
  -T /usr/bin/security \
  "${LOGIN_KEYCHAIN}" >/dev/null

ensure_in_search_list

new_sha="$(security find-identity -p codesigning "${SIGN_KEYCHAIN}" 2>/dev/null \
  | sed -n "s/^[[:space:]]*[0-9][0-9]*)[[:space:]]*\([0-9A-Fa-f]\{40\}\)[[:space:]]*\"${CERT_NAME}\".*/\1/p" \
  | head -1 || true)"

if [ -z "${new_sha}" ]; then
  echo "error: imported certificate could not be located in ${SIGN_KEYCHAIN}" >&2
  exit 1
fi

echo "Created persistent local signing identity:"
echo "  Keychain: ${SIGN_KEYCHAIN}"
echo "  Name:     ${CERT_NAME}"
echo "  SHA-1:    ${new_sha}"
echo "  DR:       identifier \"com.prabesh.daybook\" and certificate leaf = H\"$(echo "${new_sha}" | tr '[:upper:]' '[:lower:]')\""
echo
echo "build.sh and scripts/release.sh will now sign Daybook with this identity automatically."
echo "Keep an encrypted backup of ${SIGN_KEYCHAIN} if you ever build releases on another Mac."
