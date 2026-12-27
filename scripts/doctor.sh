#!/bin/bash
set -u

usage() {
    printf '%s\n' 'Usage: scripts/doctor.sh [--build-root PATH] [--worktree-name NAME]'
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
if [ "$#" -gt 0 ]; then
    if [ "$#" -eq 1 ] && { [ "$1" = '--help' ] || [ "$1" = '-h' ]; }; then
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

repo_root="$(cd "$(dirname "$0")/.." && pwd -P)"
app_path="$FINEPIN_APP_PATH"
plist_path="$app_path/Contents/Info.plist"
failures=0
checks=0
module_cache=""

json_escape() {
    local value="$1"
    value=${value//\\/\\\\}
    value=${value//\"/\\\"}
    value=${value//$'\n'/\\n}
    value=${value//$'\r'/\\r}
    printf '%s' "$value"
}

one_line() {
    printf '%s' "$1" | tr '\n\r' '  '
}

emit_check() {
    local name="$1"
    local status="$2"
    local value="$3"
    local detail="$4"
    checks=$((checks + 1))
    if [ "$status" != "PASS" ]; then
        failures=$((failures + 1))
    fi
    printf '{"check":"%s","status":"%s","value":"%s","detail":"%s"}\n' \
        "$(json_escape "$name")" \
        "$(json_escape "$status")" \
        "$(json_escape "$(one_line "$value")")" \
        "$(json_escape "$(one_line "$detail")")"
}

cleanup() {
    if [ -n "$module_cache" ]; then
        rm -rf "$module_cache"
    fi
}

trap cleanup EXIT

printf '{"schema":"finepin-doctor/v1","repository":"%s","app":"%s"}\n' \
    "$(json_escape "$repo_root")" \
    "$(json_escape "$app_path")"

head_sha=""
branch=""
if head_sha=$(git -C "$repo_root" rev-parse --verify HEAD 2>/dev/null); then
    branch=$(git -C "$repo_root" branch --show-current 2>/dev/null || true)
    if [ -z "$branch" ]; then
        branch="detached"
    fi
    emit_check "head" "PASS" "$head_sha" "branch=$branch"
else
    emit_check "head" "FAIL" "" "git rev-parse --verify HEAD failed"
fi

swift_version=""
if swift_version=$(xcrun swift --version 2>&1); then
    emit_check "swift_toolchain" "PASS" "$swift_version" "command=xcrun swift --version"
else
    emit_check "swift_toolchain" "FAIL" "$swift_version" "command=xcrun swift --version failed"
fi

xcode_version=""
developer_dir=""
xcode_select_status="FAIL"
if developer_dir=$(xcode-select -p 2>&1); then
    if xcode_version=$(xcodebuild -version 2>&1); then
        xcode_select_status="PASS"
    fi
fi
if [ "$xcode_select_status" = "PASS" ]; then
    emit_check "xcode_toolchain" "PASS" "$xcode_version" "developer_dir=$developer_dir"
else
    emit_check "xcode_toolchain" "FAIL" "$xcode_version" "developer_dir=$(one_line "$developer_dir"); xcodebuild -version failed"
fi

if [ -d "$app_path" ]; then
    resolved_app_path=$(cd "$app_path" && pwd -P)
    if [ "$resolved_app_path" = "$app_path" ]; then
        emit_check "finepin_app_path" "PASS" "$app_path" "directory=present; symlink=false"
    else
        emit_check "finepin_app_path" "FAIL" "$app_path" "resolved_path=$resolved_app_path"
    fi
else
    emit_check "finepin_app_path" "FAIL" "$app_path" "directory=missing"
fi

bundle_id=""
if [ -f "$plist_path" ] && bundle_id=$(plutil -extract CFBundleIdentifier raw -expect string "$plist_path" 2>&1); then
    bundle_id=$(one_line "$bundle_id")
    if [ "$bundle_id" = "dev.finepin.app" ]; then
        emit_check "bundle_id" "PASS" "$bundle_id" "expected=dev.finepin.app"
    else
        emit_check "bundle_id" "FAIL" "$bundle_id" "expected=dev.finepin.app"
    fi
else
    emit_check "bundle_id" "FAIL" "" "unable to read $plist_path"
fi

signing_identity_hash=""
signing_identity_status="FAIL"
if signing_identity_hash=$(finepin_signing_identity_hash 2>/dev/null); then
    if [ -n "$signing_identity_hash" ]; then
        signing_identity_status="PASS"
    fi
fi
if [ "$signing_identity_status" = "PASS" ]; then
    emit_check "signing_identity" "PASS" "$FINEPIN_SIGN_IDENTITY" "sha1=$signing_identity_hash"
else
    emit_check "signing_identity" "FAIL" "$FINEPIN_SIGN_IDENTITY" "identity missing or ambiguous; run scripts/setup-signing.sh"
fi

signature_output=""
if signature_output=$(codesign --verify --deep --strict --verbose=2 "$app_path" 2>&1); then
    signature_info=$(codesign -dv --verbose=4 "$app_path" 2>&1 || true)
    signature_identifier=$(printf '%s\n' "$signature_info" | awk -F= '$1 == "Identifier" { print substr($0, index($0, "=") + 1); exit }')
    signature_type=$(printf '%s\n' "$signature_info" | awk -F= '$1 == "Signature" { print substr($0, index($0, "=") + 1); exit }')
    signature_authority=$(printf '%s\n' "$signature_info" | awk -F= '$1 == "Authority" { print substr($0, index($0, "=") + 1); exit }')
    if [ -z "$signature_identifier" ]; then
        signature_identifier="unknown"
    fi
    if [ -z "$signature_type" ]; then
        signature_type="unknown"
    fi
    if [ "$signature_authority" = "$FINEPIN_SIGN_IDENTITY" ] && [ "$signature_type" != "adhoc" ] && [ "$signature_identifier" = "dev.finepin.app" ]; then
        emit_check "signature" "PASS" "$signature_authority" "verified=true; identifier=$signature_identifier; type=$signature_type"
    else
        emit_check "signature" "FAIL" "$signature_authority" "verified=true; identifier=$signature_identifier; type=$signature_type; expected_authority=$FINEPIN_SIGN_IDENTITY"
    fi
else
    emit_check "signature" "FAIL" "invalid" "$(one_line "$signature_output")"
fi

designated_requirement=""
if designated_requirement=$(codesign -d -r- "$app_path" 2>&1 | awk '/^(# )?designated => / { sub(/^(# )?designated => /, ""); print }'); then
    if printf '%s\n' "$designated_requirement" | grep -Fq 'identifier "dev.finepin.app"'; then
        emit_check "designated_requirement" "PASS" "$designated_requirement" "bundle_id=dev.finepin.app"
    else
        emit_check "designated_requirement" "FAIL" "$designated_requirement" "expected identifier \"dev.finepin.app\""
    fi
else
    emit_check "designated_requirement" "FAIL" "" "codesign -d -r- failed"
fi

permission_output=""
mkdir -p "$FINEPIN_DOCTOR_PATH"
if module_cache=$(mktemp -d "$FINEPIN_DOCTOR_PATH/module-cache.XXXXXX" 2>/dev/null); then
    if permission_output=$(xcrun swift -module-cache-path "$module_cache" - 2>&1 <<'SWIFT'
import ApplicationServices
import CoreGraphics
print("screen_recording=\(CGPreflightScreenCaptureAccess())")
print("accessibility=\(AXIsProcessTrusted())")
SWIFT
    ); then
        screen_recording=$(printf '%s\n' "$permission_output" | awk -F= '/^screen_recording=/ { print $2; exit }')
        accessibility=$(printf '%s\n' "$permission_output" | awk -F= '/^accessibility=/ { print $2; exit }')
        if [ "$screen_recording" = "true" ]; then
            emit_check "screen_recording_probe" "PASS" "$screen_recording" "probe=xcrun-swift; does_not_represent_finepin_app=true"
        else
            emit_check "screen_recording_probe" "FAIL" "${screen_recording:-unknown}" "CGPreflightScreenCaptureAccess=${screen_recording:-unknown}; probe=xcrun-swift; does_not_represent_finepin_app=true"
        fi
        if [ "$accessibility" = "true" ]; then
            emit_check "accessibility_probe" "PASS" "$accessibility" "probe=xcrun-swift; does_not_represent_finepin_app=true"
        else
            emit_check "accessibility_probe" "FAIL" "${accessibility:-unknown}" "AXIsProcessTrusted=${accessibility:-unknown}; probe=xcrun-swift; does_not_represent_finepin_app=true"
        fi
    else
        emit_check "screen_recording_probe" "FAIL" "unknown" "permission probe failed: $(one_line "$permission_output"); does_not_represent_finepin_app=true"
        emit_check "accessibility_probe" "FAIL" "unknown" "permission probe failed: $(one_line "$permission_output"); does_not_represent_finepin_app=true"
    fi
else
    emit_check "screen_recording_probe" "FAIL" "unknown" "unable to create Swift module cache; does_not_represent_finepin_app=true"
    emit_check "accessibility_probe" "FAIL" "unknown" "unable to create Swift module cache; does_not_represent_finepin_app=true"
fi

if [ "$failures" -eq 0 ]; then
    overall="PASS"
else
    overall="FAIL"
fi
printf '{"summary":"finepin-doctor","status":"%s","checks":%s,"failures":%s,"exit_code":%s}\n' \
    "$overall" "$checks" "$failures" "$([ "$failures" -eq 0 ] && printf 0 || printf 1)"

if [ "$failures" -eq 0 ]; then
    exit 0
fi
exit 1
