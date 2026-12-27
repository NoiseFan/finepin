#!/bin/bash
set -euo pipefail

usage() {
    printf '%s\n' 'Usage: scripts/check.sh [--build-root PATH] [--worktree-name NAME]'
}

script_dir=$(cd "$(dirname "$0")" && pwd -P)
# shellcheck source=build-path.sh
source "$script_dir/build-path.sh"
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

app="$FINEPIN_APP_PATH"
plist="$app/Contents/Info.plist"
binary="$app/Contents/MacOS/Finepin"

plutil -lint "$plist" "$app/Contents/Resources/"{en,zh-Hans}.lproj/Localizable.strings
plutil -extract CFBundleIdentifier raw -expect string "$plist" | grep -Fx dev.finepin.app
plutil -extract CFBundleExecutable raw -expect string "$plist" | grep -Fx Finepin
plutil -extract LSUIElement raw -expect bool "$plist" | grep -Fx true
[[ -f "$binary" && -x "$binary" && ! -L "$binary" ]]
[[ "$(cd "$app/Contents/MacOS" && pwd -P)" == "$FINEPIN_APP_PATH/Contents/MacOS" ]]
codesign --verify --strict -R='identifier "dev.finepin.app"' "$app"
shasum -a 256 "$binary"
