#!/bin/bash
set -euo pipefail

usage() {
    printf '%s\n' 'Usage: scripts/test.sh [--build-root PATH] [--worktree-name NAME]'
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

cd "$finepin_project_dir"
scratch_path="$FINEPIN_SWIFTPM_PATH"
module_cache="$FINEPIN_MODULE_CACHE_PATH"
mkdir -p "$scratch_path" "$module_cache"
bash "$script_dir/test-window-sheet.sh"
SWIFT_MODULECACHE_PATH="$module_cache" swift test --disable-sandbox --scratch-path "$scratch_path"
