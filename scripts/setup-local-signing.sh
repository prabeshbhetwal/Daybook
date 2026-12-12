#!/bin/bash
# Creates a persistent self-signed code-signing certificate ("Daybook Local Signing")
# in the macOS login Keychain so every Daybook build and Sparkle update keeps a
# stable designated requirement (`identifier "com.prabesh.daybook" and certificate leaf = H"..."`).
#
# Why this matters: ad-hoc signing (`codesign --sign -`) changes the binary's CDHash
# on every rebuild, causing macOS TCC to silently block Input Monitoring (MX Master 4
# haptics) and Accessibility (Site signal) after every update. A persistent identity
# keeps the designated requirement identical across updates so macOS preserves grants.
set -euo pipefail

CERT_NAME="${DAYBOOK_LOCAL_CERT_NAME:-Daybook Local Signing}"
KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"

if [ "$(uname -s)" != "Darwin" ]; then
  echo "error: this script must be run on macOS." >&2
  exit 1
fi

existing_sha="$(security find-identity -p codesigning 2>/dev/null \
  | sed -n "s/^[[:space:]]*[0-9][0-9]*)[[:space:]]*\([0-9A-Fa-f]\{40\}\)[[:space:]]*\"${CERT_NAME}\".*/\1/p" \
  | head -1 || true)"

if [ -n "${existing_sha}" ]; then
  echo "Persistent signing identity already exists in Keychain:"
  echo "  Name:   ${CERT_NAME}"
  echo "  SHA-1:  ${existing_sha}"
  echo "  DR:     identifier \"com.prabesh.daybook\" and certificate leaf = H\"$(echo "${existing_sha}" | tr '[:upper:]' '[:lower:]')\""
  exit 0
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/daybook-cert.XXXXXX")"
trap 'rm -rf "${TMP}"' EXIT

OPENSSL="/usr/bin/openssl"
[ -x "${OPENSSL}" ] || OPENSSL="$(command -v openssl)"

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

PASS="$("${OPENSSL}" rand -hex 16)"
PKCS12_ARGS=(-export -out "${TMP}/identity.p12" -inkey "${TMP}/key.pem" -in "${TMP}/cert.pem" -name "${CERT_NAME}" -passout "pass:${PASS}")
if "${OPENSSL}" pkcs12 -help 2>&1 | grep -q -- '-legacy'; then
  PKCS12_ARGS+=(-legacy)
fi
"${OPENSSL}" pkcs12 "${PKCS12_ARGS[@]}"

security import "${TMP}/identity.p12" \
  -k "${KEYCHAIN}" \
  -P "${PASS}" \
  -T /usr/bin/codesign \
  -T /usr/bin/security >/dev/null

new_sha="$(security find-identity -p codesigning 2>/dev/null \
  | sed -n "s/^[[:space:]]*[0-9][0-9]*)[[:space:]]*\([0-9A-Fa-f]\{40\}\)[[:space:]]*\"${CERT_NAME}\".*/\1/p" \
  | head -1 || true)"

if [ -z "${new_sha}" ]; then
  echo "error: imported certificate could not be located in ${KEYCHAIN}" >&2
  exit 1
fi

echo "Created persistent local signing identity:"
echo "  Name:   ${CERT_NAME}"
echo "  SHA-1:  ${new_sha}"
echo "  DR:     identifier \"com.prabesh.daybook\" and certificate leaf = H\"$(echo "${new_sha}" | tr '[:upper:]' '[:lower:]')\""
echo
echo "build.sh and scripts/release.sh will now sign Daybook with this identity automatically."
echo "Keep an encrypted backup of this Keychain identity if you ever build releases on another Mac."
