#!/bin/bash
# Creates a persistent self-signed code-signing certificate ("Daybook Local Signing")
# in a dedicated macOS keychain (`~/Library/Keychains/daybook-signing.keychain-db`)
# with access for codesign. Approve the login password item once per build
# when asked. For unattended signing, supply the same random 48 hex digits
# plus newline to setup and build via DAYBOOK_SIGN_PASSWORD_FD (an inherited
# file descriptor from the secret provider). This mode neither reads nor
# stores a login keychain password. Never pass the secret as argv.
#
# Why this matters: ad-hoc signing (`codesign --sign -`) changes the binary's CDHash
# on every rebuild, causing macOS TCC to silently block Input Monitoring (MX Master 4
# haptics) and Accessibility (Site signal) after every update. A persistent identity
# keeps the designated requirement (`identifier "com.prabesh.daybook" and certificate
# leaf = H"..."`) identical across updates so macOS preserves grants.
set -euo pipefail
set +x
umask 077
unset KC_PASS P12_PASS OLD_PASS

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
if [ -L "${SIGN_KEYCHAIN}" ]; then
  fail "refusing to use a symlinked keychain. Inspect it in Keychain Access."
fi
REPLACE=0
if [ -e "${SIGN_KEYCHAIN}" ]; then
  [ -f "${SIGN_KEYCHAIN}" ] || fail "unexpected signing keychain file type."
  [ "${FORCE_REPLACE}" -eq 1 ] ||
    fail "signing keychain already exists. Inspect it in Keychain Access and back it up before deliberately using --force-replace. Replacement changes the signing identity."
  REPLACE=1
fi

USE_LOGIN=1
REPLACE_PASSWORD=0
if [ -n "${DAYBOOK_SIGN_PASSWORD_FD:-}" ]; then
  USE_LOGIN=0
else
  # A missing login keychain can yield the same status as a missing item.
  [ ! -L "${LOGIN_KEYCHAIN}" ] || fail "refusing to use a symlinked login keychain."
  [ -f "${LOGIN_KEYCHAIN}" ] || fail "login keychain not found at ${LOGIN_KEYCHAIN}."
  if /usr/bin/security find-generic-password -a "${PASS_ACCOUNT}" -s "${PASS_SERVICE}" "${LOGIN_KEYCHAIN}" >/dev/null 2>&1; then
    [ "${FORCE_REPLACE}" -eq 1 ] ||
      fail "the signing password already exists. Inspect it in Keychain Access before using --force-replace."
    OLD_PASS="$(/usr/bin/security find-generic-password -a "${PASS_ACCOUNT}" -s "${PASS_SERVICE}" -w "${LOGIN_KEYCHAIN}")" ||
      fail "unlock the login keychain and approve access to the existing signing password."
    [[ "${OLD_PASS}" =~ ^[0-9a-fA-F]{48}$ ]] || fail "unexpected signing password format. Inspect the login keychain."
    REPLACE_PASSWORD=1
  else
    # errSecItemNotFound (-25300) as an eight-bit exit status.
    [ "$?" -eq 44 ] || fail "could not look up the signing password. Check access to the login keychain."
  fi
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

add_login_password() {
  # An empty trusted-app path removes implicit access for the creator.
  security_stdin add-generic-password -a "${PASS_ACCOUNT}" -s "$1" -w "$2" -T "" "${LOGIN_KEYCHAIN}"
}

remove_login_password() {
  /usr/bin/security delete-generic-password -a "${PASS_ACCOUNT}" -s "$1" "${LOGIN_KEYCHAIN}" >/dev/null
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
RECOVERY_SERVICE=""
PASSWORD_REMOVED=0
PASSWORD_ADDED=0
cleanup() {
  local status=$?
  # A failed password write or keychain replacement must leave the old
  # identity usable. Retain its protected recovery item if rollback fails.
  if [ "${CREATED}" -eq 0 ]; then
    if [ "${PASSWORD_ADDED}" -eq 1 ] && ! remove_login_password "${PASS_SERVICE}"; then
      echo "error: could not undo the new signing password. Inspect the login keychain." >&2
    fi
    if [ "${PASSWORD_REMOVED}" -eq 1 ] && ! (add_login_password "${PASS_SERVICE}" "${OLD_PASS}"); then
      echo "error: recover the previous signing password from ${RECOVERY_SERVICE} in Keychain Access." >&2
      RECOVERY_SERVICE=""
    fi
  fi
  if [ -n "${RECOVERY_SERVICE}" ] && ! remove_login_password "${RECOVERY_SERVICE}"; then
    echo "error: remove the temporary ${RECOVERY_SERVICE} item in Keychain Access." >&2
    status=1
  fi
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
if [ "${USE_LOGIN}" -eq 0 ]; then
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

# Complete login keychain writes before removing a working signing keychain.
# Metadata lookup alone can succeed while the login keychain is locked.
[[ "${SIGN_KEYCHAIN}${TMP}" != *[\"\\$'\n'$'\r']* ]] || fail "unsupported keychain or temporary path."
if [ "${USE_LOGIN}" -eq 1 ]; then
  if [ "${REPLACE_PASSWORD}" -eq 1 ]; then
    # -U would inherit the old trusted apps. Save the old password under
    # a fresh ACL before replacing its item, even if the next write fails.
    service="${PASS_SERVICE}-recovery-${TMP##*/}"
    add_login_password "${service}" "${OLD_PASS}"
    RECOVERY_SERVICE="${service}"
    remove_login_password "${PASS_SERVICE}" || fail "could not replace the old signing password. Inspect the login keychain."
    PASSWORD_REMOVED=1
  fi
  add_login_password "${PASS_SERVICE}" "${KC_PASS}"
  PASSWORD_ADDED=1
fi
if [ "${REPLACE}" -eq 1 ]; then
  [ ! -L "${SIGN_KEYCHAIN}" ] && [ -f "${SIGN_KEYCHAIN}" ] || fail "signing keychain changed during setup."
  /usr/bin/security delete-keychain "${SIGN_KEYCHAIN}" || fail "could not remove the old signing keychain. Inspect it in Keychain Access."
fi
security_stdin create-keychain -p "${KC_PASS}" "${SIGN_KEYCHAIN}"
CREATED=1
/usr/bin/security set-keychain-settings -l -t 300 "${SIGN_KEYCHAIN}"
security_stdin unlock-keychain -p "${KC_PASS}" "${SIGN_KEYCHAIN}"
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
if [ "${USE_LOGIN}" -eq 1 ]; then
  echo "build.sh and scripts/release.sh can now use this identity. Approve password access when prompted."
else
  echo "Supply the same signing password via DAYBOOK_SIGN_PASSWORD_FD for subsequent builds."
fi
echo "Back up ${SIGN_KEYCHAIN} and its password now: docs/release-keys.md says how."
echo "Without both, a release cannot keep this identity."
