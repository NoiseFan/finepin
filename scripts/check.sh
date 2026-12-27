#!/bin/bash
set -euo pipefail

usage() {
    printf '%s\n' 'Usage: scripts/check.sh [--build-root PATH] [--worktree-name NAME]'
    printf '%s\n' 'Requires the reusable Finepin Signing identity. Set FINEPIN_SIGN_IDENTITY to override its name.'
}

script_dir=$(cd "$(dirname "$0")" && pwd -P)
# shellcheck source=build-path.sh
source "$script_dir/build-path.sh"
# shellcheck source=signing.sh
source "$script_dir/signing.sh"
if ! finepin_parse_artifact_args "$@"; then
    usage >&2
    exit 2
fi
if ((${#finepin_remaining_args[@]})); then
    set -- "${finepin_remaining_args[@]}"
else
    set --
fi
if (($# > 0)); then
    if (($# == 1)) && [[ "$1" == '--help' || "$1" == '-h' ]]; then
        usage
        exit 0
    fi
    printf 'Unknown argument: %s\n' "$1" >&2
    usage >&2
    exit 2
fi
finepin_resolve_artifact_paths
finepin_require_signing_identity

app="$FINEPIN_APP_PATH"
plist="$app/Contents/Info.plist"
binary="$app/Contents/MacOS/Finepin"

plutil -lint "$plist" "$app/Contents/Resources/"{en,zh-Hans}.lproj/Localizable.strings
plutil -extract CFBundleIdentifier raw -expect string "$plist" | grep -Fx dev.finepin.app
plutil -extract CFBundleExecutable raw -expect string "$plist" | grep -Fx Finepin
plutil -extract LSUIElement raw -expect bool "$plist" | grep -Fx true
[[ -f "$binary" && -x "$binary" && ! -L "$binary" ]]
[[ "$(cd "$app/Contents/MacOS" && pwd -P)" == "$FINEPIN_APP_PATH/Contents/MacOS" ]]
codesign --verify --deep --strict -R='identifier "dev.finepin.app"' "$app"
signature_details=$(finepin_signature_details "$app")
printf '%s\n' "$signature_details" | grep -Fqx "Authority=$FINEPIN_SIGN_IDENTITY"
printf '%s\n' "$signature_details" | grep -Fqx 'Signature=adhoc' && {
    printf '%s\n' 'Finepin.app has an ad hoc signature. Use scripts/build.sh with Finepin Signing.' >&2
    exit 1
} || true
printf '%s\n' "$signature_details" | grep -Fqx 'Identifier=dev.finepin.app'
designated_requirement=$(finepin_designated_requirement "$app")
[[ "$designated_requirement" == *'identifier "dev.finepin.app"'* ]]
[[ -n "$designated_requirement" ]]
shasum -a 256 "$binary"
