#!/bin/bash
set -euo pipefail

<<<<<<< HEAD
usage() {
    printf '%s\n' 'Usage: scripts/build.sh [--build-root PATH] [--worktree-name NAME]'
    printf '%s\n' 'Requires the reusable Finepin Signing identity.'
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
cd "$finepin_project_dir"

app="$FINEPIN_APP_PATH"
module_cache="$FINEPIN_MODULE_CACHE_PATH"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$module_cache"
# Remove the prior seal before replacing generated files so a failed or
# interrupted codesign cannot leave a stale CodeResources manifest behind.
rm -rf "$app/Contents/_CodeSignature"
find "$app/Contents" -name '*.cstemp' -type f -delete
xcrun swiftc -swift-version 6 -module-cache-path "$module_cache" \
    Sources/FinepinCore/MenuBarConfiguration.swift Sources/*.swift \
=======
cd "$(dirname "$0")/.."
app=.build/Finepin.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
xcrun swiftc -swift-version 6 -module-cache-path .build/ModuleCache \
    Sources/FinepinCore/MenuBarConfiguration.swift Sources/*.swift \
>>>>>>> 8a13671 (feat(capture): add region screenshot flow)
    -o "$app/Contents/MacOS/Finepin"
cp Info.plist "$app/Contents/"
cp -R Resources/*.lproj "$app/Contents/Resources/"
codesign --force --timestamp=none --sign "$FINEPIN_SIGN_IDENTITY_HASH" "$app"
codesign --verify --deep --strict --requirements='identifier "dev.finepin.app"' "$app"
printf '%s\n' "$app"
