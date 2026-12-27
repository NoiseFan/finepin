#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
app="${1:-.build/Finepin.app}"

[[ -f LICENSE && -f NOTICE ]]

# NOTICE, LICENSE, and source provenance headers intentionally contain the
# upstream attribution. User-visible resources, bundle metadata, E2E reports,
# and release binaries must not.
product_paths=(Resources Info.plist E2E)
if rg -n -i --glob '!NOTICE' --glob '!LICENSE' 'plonk|ostapondo' "${product_paths[@]}"; then
    printf '%s\n' 'FINEPIN_RELEASE_SCAN_FAIL product branding leak' >&2
    exit 1
fi

if [[ -e "$app" ]]; then
    app_paths=("$app/Contents/Info.plist" "$app/Contents/Resources" "$app/Contents/MacOS")
    if rg -a -n -i 'plonk|ostapondo' "${app_paths[@]}"; then
        printf '%s\n' 'FINEPIN_RELEASE_SCAN_FAIL bundle branding leak' >&2
        exit 1
    fi
fi

printf 'FINEPIN_RELEASE_SCAN_PASS app=%s license=present notice=present\n' "$app"
