#!/bin/bash
# Creates a persistent self-signed code-signing certificate ("Daybook Local Signing")
# in a dedicated macOS keychain (`~/Library/Keychains/daybook-signing.keychain-db`)
# with access for codesign. Approve the login password item once per build
# when asked. For unattended signing, supply the same random 48 hex digits
# plus newline to setup and build via DAYBOOK_SIGN_PASSWORD_FD (an inherited
# file descriptor from the secret provider). Never pass the secret as argv.
#
# Why this matters: ad-hoc signing (`codesign --sign -`) changes the binary's CDHash
# on every rebuild, causing macOS TCC to silently block Input Monitoring (MX Master 4
# haptics) and Accessibility (Site signal) after every update. A persistent identity
# keeps the designated requirement (`identifier "com.prabesh.daybook" and certificate
# leaf = H"..."`) identical across updates so macOS preserves grants.
set -euo pipefail
set +x
umask 077
unset KC_PASS P12_PASS

fail() { echo "error: $*" >&2; exit 1; }

FORCE_REPLACE=0
if [ "$#" -eq 1 ] && [ "$1" = "--force-replace" ]; then
  FORCE_REPLACE=1
elif [ "$#" -ne 0 ]; then
  fail "usage: $0 [--force-replace]"
fi

CERT_NAME="${DAYBOOK_LOCAL_CERT_NAME:-Daybook Local Signing}"
SIGN_KEYCHAIN="${HOME}/Library/Keychains/daybook-signing.keychain-db"
LOGIN_KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"
PASS_SERVICE="daybook-signing-keychain"
PASS_ACCOUNT="Daybook"

if [ "$(uname -s)" != "Darwin" ]; then
  echo "error: this script must be run on macOS." >&2
  exit 1
fi

# Never infer permission to replace an identity from failed access or lookup.
# Check before even attempting to read the login keychain.
if [ -L "${SIGN_KEYCHAIN}" ] || [ -L "${LOGIN_KEYCHAIN}" ]; then
  fail "refusing to use a symlinked keychain. Inspect it in Keychain Access."
fi
REPLACE=0
if [ -e "${SIGN_KEYCHAIN}" ]; then
  [ -f "${SIGN_KEYCHAIN}" ] || fail "unexpected signing keychain file type."
  [ "${FORCE_REPLACE}" -eq 1 ] ||
    fail "signing keychain already exists. Inspect it in Keychain Access and back it up before deliberately using --force-replace. Replacement changes the signing identity."
  REPLACE=1
fi

# -U merges the old trusted-app list into the new one. Only an explicit
# replacement may remove the matching password item and create a fresh ACL.
REPLACE_PASSWORD=0
if /usr/bin/security find-generic-password -a "${PASS_ACCOUNT}" -s "${PASS_SERVICE}" "${LOGIN_KEYCHAIN}" >/dev/null 2>&1; then
  [ "${FORCE_REPLACE}" -eq 1 ] ||
    fail "the signing password already exists. Inspect it in Keychain Access before using --force-replace."
  REPLACE_PASSWORD=1
else
  # errSecItemNotFound (-25300) as an eight-bit exit status.
  [ "$?" -eq 44 ] || fail "could not look up the signing password. Check access to the login keychain."
fi

# security's password options have no file argument. Feed exactly one command
# per process on stdin so its exit status is checked and ps sees only -i.
# Quote every argument for security's own parser, including the empty ACL.
security_stdin() {
  local arg line=""
  for arg in "$@"; do
    [[ "${arg}" != *[\"\\$'\n'$'\r']* ]] || fail "unsupported character in security argument."
    line="${line}\"${arg}\" "
  done
  printf '%s\n' "${line}" | /usr/bin/security -i >/dev/null ||
    fail "security $1 failed. Inspect the keychains in Keychain Access before retrying."
}

ensure_in_search_list() {
  local current=()
  local line cleaned listing
  listing="$(/usr/bin/security list-keychains -d user)" || fail "could not read the user keychain search list."
  while IFS= read -r line; do
    cleaned="$(printf '%s\n' "${line}" | sed 's/^[[:space:]]*"\(.*\)"[[:space:]]*$/\1/')"
    [ -n "${cleaned}" ] || continue
    [ "${cleaned}" != "${SIGN_KEYCHAIN}" ] || return 0
    current+=("${cleaned}")
  done <<< "${listing}"
  /usr/bin/security list-keychains -d user -s "${current[@]+"${current[@]}"}" "${SIGN_KEYCHAIN}"
}

TMP="$(mktemp -d "${TMPDIR:-/tmp}/daybook-cert.XXXXXX")"
CREATED=0
cleanup() {
  local status=$?
  if [ "${CREATED}" -eq 1 ] && ! /usr/bin/security lock-keychain "${SIGN_KEYCHAIN}"; then
    echo "error: lock the signing keychain in Keychain Access." >&2
    status=1
  fi
  rm -rf "${TMP}"
  exit "${status}"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

OPENSSL="/usr/bin/openssl"
if [ -n "${DAYBOOK_SIGN_PASSWORD_FD:-}" ]; then
  [[ "${DAYBOOK_SIGN_PASSWORD_FD}" =~ ^[0-9]+$ ]] &&
    IFS= read -r KC_PASS <&"${DAYBOOK_SIGN_PASSWORD_FD}" &&
    [[ "${KC_PASS}" =~ ^[0-9a-fA-F]{48}$ ]] || fail "expected 48 hex digits and newline on the signing password descriptor."
else
  KC_PASS="$("${OPENSSL}" rand -hex 24)"
fi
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

PKCS12_ARGS=(-export -out "${TMP}/identity.p12" -inkey "${TMP}/key.pem" -in "${TMP}/cert.pem" -name "${CERT_NAME}" -passout stdin)
if "${OPENSSL}" pkcs12 -help 2>&1 | grep -q -- '-legacy'; then
  PKCS12_ARGS+=(-legacy)
fi
printf '%s\n' "${P12_PASS}" | "${OPENSSL}" pkcs12 "${PKCS12_ARGS[@]}"

# Validate paths before the only destructive operation.
[[ "${SIGN_KEYCHAIN}${TMP}" != *[\"\\$'\n'$'\r']* ]] || fail "unsupported keychain or temporary path."
if [ "${REPLACE}" -eq 1 ]; then
  [ ! -L "${SIGN_KEYCHAIN}" ] && [ -f "${SIGN_KEYCHAIN}" ] || fail "signing keychain changed during setup."
  /usr/bin/security delete-keychain "${SIGN_KEYCHAIN}" || fail "could not remove the old signing keychain. Inspect it in Keychain Access."
fi
security_stdin create-keychain -p "${KC_PASS}" "${SIGN_KEYCHAIN}"
CREATED=1
/usr/bin/security set-keychain-settings -l -t 300 "${SIGN_KEYCHAIN}"
security_stdin unlock-keychain -p "${KC_PASS}" "${SIGN_KEYCHAIN}"
if [ "${REPLACE_PASSWORD}" -eq 1 ]; then
  /usr/bin/security delete-generic-password -a "${PASS_ACCOUNT}" -s "${PASS_SERVICE}" "${LOGIN_KEYCHAIN}" >/dev/null ||
    fail "could not replace the old signing password. Inspect the login keychain."
fi
# An explicit empty trusted-app path removes implicit access for the creator.
security_stdin add-generic-password -a "${PASS_ACCOUNT}" -s "${PASS_SERVICE}" \
  -w "${KC_PASS}" -T "" "${LOGIN_KEYCHAIN}"
security_stdin import "${TMP}/identity.p12" -k "${SIGN_KEYCHAIN}" -P "${P12_PASS}" -T /usr/bin/codesign
unset P12_PASS
security_stdin set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "${KC_PASS}" "${SIGN_KEYCHAIN}"
unset KC_PASS
ensure_in_search_list

identities="$(/usr/bin/security find-identity -p codesigning "${SIGN_KEYCHAIN}")" ||
  fail "could not look up signing identities. Check access in Keychain Access."
new_sha="$(printf '%s\n' "${identities}" | grep -F "\"${CERT_NAME}\"" \
  | sed -n 's/^[[:space:]]*[0-9][0-9]*)[[:space:]]*\([0-9A-Fa-f]\{40\}\)[[:space:]]*".*/\1/p' \
  | head -1)" || fail "could not locate the imported identity. Inspect the signing keychain."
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
echo "build.sh and scripts/release.sh can now use this identity. Approve password access when prompted."
echo "Keep an encrypted backup of ${SIGN_KEYCHAIN} if you ever build releases on another Mac."
