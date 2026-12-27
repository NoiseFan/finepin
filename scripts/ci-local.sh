#!/usr/bin/env bash
set -uo pipefail

usage() {
    printf '%s\n' 'Usage: scripts/ci-local.sh [--build-root PATH] [--worktree-name NAME]'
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
if ! finepin_resolve_artifact_paths; then
    exit 2
fi
if ((${#finepin_explicit_artifact_args[@]})); then
    artifact_cli_args=("${finepin_explicit_artifact_args[@]}")
else
    artifact_cli_args=()
fi
repo_root=$(cd "$script_dir/.." && pwd -P)
preferred_developer_dir=/Applications/Xcode.app/Contents/Developer

fail_toolchain() {
    local reason="$1"
    printf 'CI_LOCAL_FAIL boundary=toolchain exit=2 reason=%s path=%s\n' "$reason" "$preferred_developer_dir" >&2
    exit 2
}

if [[ ! -d "$preferred_developer_dir" ]]; then
    fail_toolchain missing-full-xcode
fi
if [[ ! -x "$preferred_developer_dir/usr/bin/xcodebuild" ]]; then
    fail_toolchain missing-xcodebuild
fi

xcode_version=$(DEVELOPER_DIR="$preferred_developer_dir" "$preferred_developer_dir/usr/bin/xcodebuild" -version 2>&1)
xcode_status=$?
if ((xcode_status != 0)); then
    printf '%s\n' "$xcode_version" >&2
    fail_toolchain xcodebuild-unavailable
fi

swift_path=$(DEVELOPER_DIR="$preferred_developer_dir" xcrun --find swift 2>&1)
swift_status=$?
if ((swift_status != 0)); then
    printf '%s\n' "$swift_path" >&2
    fail_toolchain swift-unavailable
fi
case "$swift_path" in
    "$preferred_developer_dir"/*) ;;
    *)
        printf '%s\n' "$swift_path" >&2
        fail_toolchain swift-is-not-from-full-xcode
        ;;
esac

export DEVELOPER_DIR="$preferred_developer_dir"
cd "$repo_root" || {
    printf 'CI_LOCAL_FAIL boundary=workspace exit=2 reason=repository-unavailable path=%s\n' "$repo_root" >&2
    exit 2
}

printf 'CI_LOCAL_TOOLCHAIN developer_dir=%s\n' "$DEVELOPER_DIR"
printf 'CI_LOCAL_BUILD_ROOT path=%s\n' "$FINEPIN_BUILD_ROOT"
printf 'CI_LOCAL_APP path=%s\n' "$FINEPIN_APP_PATH"
printf '%s\n' "$xcode_version" | sed 's/^/CI_LOCAL_TOOLCHAIN_INFO /'

run_stage() {
    local name="$1"
    shift
    local stage_status

    printf 'STAGE_START name=%s\n' "$name"
    "$@"
    stage_status=$?
    printf 'STAGE_EXIT name=%s code=%d\n' "$name" "$stage_status"
    if ((stage_status != 0)); then
        printf 'CI_LOCAL_FAIL boundary=%s exit=%d\n' "$name" "$stage_status" >&2
        exit "$stage_status"
    fi
    printf 'STAGE_PASS name=%s\n' "$name"
}

run_script_with_artifact_args() {
    local script="$1"
    shift
    if ((${#artifact_cli_args[@]})); then
        bash "$script" "${artifact_cli_args[@]}" "$@"
    else
        bash "$script" "$@"
    fi
}

run_stage lint.self-test bash scripts/lint.sh --self-test
run_stage unit run_script_with_artifact_args scripts/test.sh
run_stage app.build run_script_with_artifact_args scripts/build.sh
run_stage bundle.check run_script_with_artifact_args scripts/check.sh
run_stage e2e.discovery run_script_with_artifact_args scripts/e2e.sh --list
run_stage e2e.app.launch.identity run_script_with_artifact_args scripts/e2e.sh --case app.launch.identity

printf 'CI_LOCAL_PASS stages=6\n'
