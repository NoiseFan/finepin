#!/bin/bash
set -euo pipefail

usage() {
    printf '%s\n' 'Usage: scripts/e2e.sh [--build-root PATH] [--worktree-name NAME] [--list|--case ID|--all|--help]'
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
if (($# == 1)) && [[ "$1" == '--help' || "$1" == '-h' ]]; then
    usage
    exit 0
fi
finepin_resolve_artifact_paths

runner_dir="$FINEPIN_E2E_PATH"
runner="$runner_dir/finepin-e2e"
sources=("$finepin_project_dir"/E2E/*.swift)
manifest="$finepin_project_dir/E2E/plans.json"
module_cache="$runner_dir/ModuleCache"

mkdir -p "$runner_dir" "$module_cache"
rebuild=false
for source_file in "$script_dir/e2e.sh" "$manifest" "${sources[@]}"; do
    if [[ ! -x "$runner" || "$source_file" -nt "$runner" ]]; then
        rebuild=true
        break
    fi
done
if "$rebuild"; then
    xcrun swiftc -swift-version 6 -parse-as-library -module-cache-path "$module_cache" \
        -framework AppKit -framework ApplicationServices "${sources[@]}" -o "$runner"
fi

export FINEPIN_E2E_ROOT="$finepin_project_dir"
: "${FINEPIN_APP:=$FINEPIN_APP_PATH}"
export FINEPIN_APP
exec "$runner" "$@"
