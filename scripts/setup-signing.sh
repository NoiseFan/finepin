#!/usr/bin/env bash
set -euo pipefail

usage() {
    printf '%s\n' 'Usage: scripts/setup-signing.sh [--help]'
    printf '%s\n' 'Creates or reuses the local Finepin Signing identity in the login keychain.'
    printf '%s\n' 'The private key is generated temporarily and imported into the keychain.'
}

if (($# > 0)); then
    if (($# == 1)) && [[ "$1" == '--help' || "$1" == '-h' ]]; then
        usage
        exit 0
    fi
    printf 'Unknown argument: %s\n' "$1" >&2
    usage >&2
    exit 2
fi

script_dir=$(cd "$(dirname "$0")" && pwd -P)
# shellcheck source=signing.sh
source "$script_dir/signing.sh"

run_security() {
    local label="$1"
    local command="$2"
    shift 2
    if ! perl -e 'alarm 30; exec @ARGV' security "$command" "$@"; then
        printf 'Finepin signing security operation failed or timed out: %s (%s)\n' "$label" "$command" >&2
        return 1
    fi
}

if [[ "${FINEPIN_SIGNING_SELF_TEST:-}" == true ]]; then
    run_security self-test list-keychains -d user >/dev/null
    printf '%s\n' 'FINEPIN_SIGNING_SELF_TEST_PASS'
    exit 0
fi

identity_status=0
identity_hash=$(finepin_signing_identity_hash) || identity_status=$?
if ((identity_status == 0)); then
    if [[ -n "$identity_hash" ]]; then
        printf 'Reusing Finepin signing identity "%s" (%s).\n' "$FINEPIN_SIGN_IDENTITY" "$identity_hash"
        exit 0
    fi
elif ((identity_status == 2)); then
    printf 'More than one valid codesigning identity is named "%s". Resolve the duplicate manually.\n' "$FINEPIN_SIGN_IDENTITY" >&2
    exit 2
else
    printf 'Cannot query Finepin signing identities without an interactive security prompt.\n' >&2
    exit 1
fi

if ! command -v openssl >/dev/null 2>&1; then
    printf '%s\n' 'Cannot create Finepin Signing: openssl is unavailable.' >&2
    exit 2
fi

ci_keychain=false
keychain="$HOME/Library/Keychains/login.keychain-db"
keychain_password=''
if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
    ci_keychain=true
    keychain="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/finepin-signing.keychain-db"
    keychain_password=$(openssl rand -hex 32)
    run_security delete-keychain delete-keychain "$keychain" >/dev/null 2>&1 || true
    run_security create-keychain create-keychain -p "$keychain_password" "$keychain" >/dev/null
    run_security set-keychain-settings set-keychain-settings -lut 21600 "$keychain" >/dev/null
    run_security unlock-keychain unlock-keychain -p "$keychain_password" "$keychain" >/dev/null
    keychains=("$keychain")
    if [[ -f "$HOME/Library/Keychains/login.keychain-db" ]]; then
        keychains+=("$HOME/Library/Keychains/login.keychain-db")
    fi
    run_security list-keychains list-keychains -d user -s "${keychains[@]}" >/dev/null
    if [[ -n "${GITHUB_ENV:-}" ]]; then
        printf 'FINEPIN_CI_KEYCHAIN=%s\n' "$keychain" >> "$GITHUB_ENV"
    fi
elif [[ ! -f "$keychain" ]]; then
    printf 'Cannot create Finepin Signing: the user login keychain is unavailable: %s\n' "$keychain" >&2
    exit 2
fi

temporary_directory=$(mktemp -d "${TMPDIR:-/tmp}/finepin-signing.XXXXXX")
cleanup() {
    rm -rf "$temporary_directory"
}
trap cleanup EXIT

openssl_config="$temporary_directory/openssl.cnf"
certificate="$temporary_directory/finepin-signing.cer"
private_key="$temporary_directory/finepin-signing.key"
traditional_private_key="$temporary_directory/finepin-signing-rsa.key"

cat >"$openssl_config" <<'OPENSSL_CONFIG'
[req]
distinguished_name = distinguished_name
x509_extensions = certificate_extensions
prompt = no

[distinguished_name]
CN = Finepin Signing
O = Finepin Development

[certificate_extensions]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
OPENSSL_CONFIG

if ! openssl req -new -x509 -newkey rsa:3072 -sha256 -nodes -days 3650 \
    -config "$openssl_config" -keyout "$private_key" -out "$certificate" >/dev/null 2>&1; then
    printf '%s\n' 'Cannot create Finepin Signing: OpenSSL certificate generation failed.' >&2
    exit 1
fi

# Keep this conversion portable because hosted runners can select either
# Homebrew OpenSSL or the system LibreSSL implementation.
# OpenSSL 3 accepts -traditional, while the system LibreSSL shipped on some
# hosted macOS images rejects that option. Its default RSA output is already
# the format accepted by security import, so retry without the version-specific
# flag before failing.
if ! openssl rsa -traditional -in "$private_key" -out "$traditional_private_key" >/dev/null 2>&1; then
    if ! openssl rsa -in "$private_key" -out "$traditional_private_key" >/dev/null 2>&1; then
        printf '%s\n' 'Cannot create Finepin Signing: OpenSSL private-key conversion failed.' >&2
        exit 1
    fi
fi

run_security import-certificate import "$certificate" -f x509 -t cert -k "$keychain" -T /usr/bin/codesign >/dev/null
run_security import-private-key import "$traditional_private_key" -f openssl -t priv -k "$keychain" \
    -T /usr/bin/codesign >/dev/null
if [[ "$ci_keychain" == true ]]; then
    run_security set-key-partition-list set-key-partition-list -S apple-tool:,apple:,codesign: -s \
        -k "$keychain_password" "$keychain" >/dev/null
    certificate_details=$(perl -e 'alarm 30; exec @ARGV' security find-certificate -a -Z \
        -c "$FINEPIN_SIGN_IDENTITY" "$keychain" 2>&1) || {
        printf '%s\n' 'Finepin signing certificate lookup failed or timed out.' >&2
        exit 1
    }
    identity_hash=$(awk '/SHA-1 hash:/ { print $3; exit }' <<<"$certificate_details")
    if [[ -z "$identity_hash" ]]; then
        printf '%s\n' 'Finepin signing certificate SHA-1 was not found in the ephemeral keychain.' >&2
        exit 1
    fi
    export FINEPIN_SIGNING_KEYCHAIN="$keychain" FINEPIN_SIGNING_IDENTITY_HASH="$identity_hash"
    if [[ -n "${GITHUB_ENV:-}" ]]; then
        printf 'FINEPIN_SIGNING_KEYCHAIN=%s\n' "$keychain" >> "$GITHUB_ENV"
        printf 'FINEPIN_SIGNING_IDENTITY_HASH=%s\n' "$identity_hash" >> "$GITHUB_ENV"
    fi
fi
if [[ "$ci_keychain" == true ]]; then
    # A hosted job must not invoke the interactive trust prompt. The imported
    # identity and key partition list are sufficient for codesign in this job.
    :
else
    run_security add-trusted-cert add-trusted-cert -d -r trustRoot -k "$keychain" "$certificate" >/dev/null
fi

if [[ "$ci_keychain" == true ]]; then
    :
elif ! identity_hash=$(finepin_signing_identity_hash); then
    printf '%s\n' 'Finepin Signing was imported, but macOS did not expose one valid codesigning identity.' >&2
    exit 1
fi
if [[ "$ci_keychain" != true && -z "$identity_hash" ]]; then
    printf '%s\n' 'Finepin Signing was imported, but macOS did not expose a valid codesigning identity.' >&2
    exit 1
fi

printf 'Created Finepin signing identity "%s" (%s) in %s.\n' "$FINEPIN_SIGN_IDENTITY" "$identity_hash" "$keychain"
printf '%s\n' 'The identity is reused by future builds. No private-key password is stored in the repository.'
