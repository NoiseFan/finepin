#!/usr/bin/env bash

# Shared signing helpers. This file is sourced by build and check entry points.

FINEPIN_SIGN_IDENTITY='Finepin Signing'

finepin_signing_identity_hash() {
    local identity_name="$FINEPIN_SIGN_IDENTITY"
    local identity_output
    if [[ -n "${FINEPIN_SIGNING_KEYCHAIN:-}" ]]; then
        identity_output=$(perl -e 'alarm 30; exec @ARGV' security find-certificate -a -Z \
            -c "$identity_name" "$FINEPIN_SIGNING_KEYCHAIN" 2>/dev/null) || return 3
        awk '/SHA-1 hash:/ { print $3; exit }' <<<"$identity_output"
        return 0
    fi
    identity_output=$(perl -e 'alarm 30; exec @ARGV' security find-identity -v -p codesigning 2>/dev/null) || return 3
    printf '%s\n' "$identity_output" |
        awk -v expected="$identity_name" '
            index($0, "\"" expected "\"") {
                count += 1
                identity = $2
            }
            END {
                if (count == 1) {
                    print identity
                } else if (count > 1) {
                    exit 2
                }
            }
        '
}

finepin_require_signing_identity() {
    local identity_name="$FINEPIN_SIGN_IDENTITY"
    local identity_hash
    identity_hash=$(finepin_signing_identity_hash "$identity_name") || {
        printf 'Finepin signing identity is missing or ambiguous: %s\n' "$identity_name" >&2
        printf 'Create it once with: bash scripts/setup-signing.sh\n' >&2
        return 2
    }
    if [[ -z "$identity_hash" ]]; then
        printf 'Finepin signing identity is not installed: %s\n' "$identity_name" >&2
        printf 'Create it once with: bash scripts/setup-signing.sh\n' >&2
        return 2
    fi
    FINEPIN_SIGN_IDENTITY="$identity_name"
    FINEPIN_SIGN_IDENTITY_HASH="$identity_hash"
    export FINEPIN_SIGN_IDENTITY FINEPIN_SIGN_IDENTITY_HASH
}

finepin_signature_details() {
    local app_path=$1
    codesign -dv --verbose=4 "$app_path" 2>&1
}

finepin_designated_requirement() {
    local app_path=$1
    codesign -d -r- "$app_path" 2>&1 |
        awk '/^(# )?designated => / { sub(/^(# )?designated => /, ""); print }'
}
