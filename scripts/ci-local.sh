#!/usr/bin/env bash
set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd -P)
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
printf '%s\n' "$xcode_version" | sed 's/^/CI_LOCAL_TOOLCHAIN_INFO /'

run_stage() {
    local name="$1"
    shift
    local status

    printf 'STAGE_START name=%s\n' "$name"
    "$@"
    status=$?
    printf 'STAGE_EXIT name=%s code=%d\n' "$name" "$status"
    if ((status != 0)); then
        printf 'CI_LOCAL_FAIL boundary=%s exit=%d\n' "$name" "$status" >&2
        exit "$status"
    fi
    printf 'STAGE_PASS name=%s\n' "$name"
}

run_stage lint.self-test bash scripts/lint.sh --self-test
run_stage unit bash scripts/test.sh
run_stage app.build bash scripts/build.sh
run_stage bundle.check bash scripts/check.sh
run_stage e2e.discovery bash scripts/e2e.sh --list
run_stage e2e.app.launch.identity bash scripts/e2e.sh --case app.launch.identity

printf 'CI_LOCAL_PASS stages=6\n'
